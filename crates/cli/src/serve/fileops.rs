//! The file tree's operations on entries of a project (`file/create`,
//! `file/move`, `file/copy`, `file/delete`): New File, New Folder, Rename,
//! Duplicate and Delete in the desktop app's Files tab, for a local project
//! and one on a remote host alike.
//!
//! Paths follow `file/read`'s rules (repository-relative or absolute, inside
//! the workspace roots), except that the last component is never followed
//! when it is a symlink: the entry itself is renamed, copied or deleted, not
//! what it points at. The project root and `.git` are refused.

use super::dto::*;
use super::{blocking, to_value, RpcResult, Server};
use ctx_core::{CtxError, Result};
use ctx_security::PathPolicy;
use serde_json::Value;
use std::path::{Component, Path, PathBuf};

/// `user_path`'s entry: its parent resolved through the path policy (so it
/// lies inside a workspace root, symlinks followed) joined with its name.
fn resolve_entry(paths: &PathPolicy, user_path: &str) -> Result<PathBuf> {
    let raw = Path::new(user_path);
    let name = match raw.components().next_back() {
        Some(Component::Normal(name)) => name.to_os_string(),
        _ => return Err(CtxError::InvalidArgument(format!("{user_path:?} does not name a file or folder"))),
    };
    let parent = match raw.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => paths.resolve(&parent.to_string_lossy())?,
        _ => paths.primary_root().to_path_buf(),
    };
    let absolute = parent.join(name);
    let relative = paths.relative(&absolute);
    if relative.is_empty() || paths.roots().iter().any(|root| root == &absolute) {
        return Err(CtxError::InvalidArgument("the project folder itself cannot be changed here".into()));
    }
    if relative == ".git" || relative.starts_with(".git/") {
        return Err(CtxError::PermissionDenied("git's own files are not changed from the file tree".into()));
    }
    Ok(absolute)
}

/// Whether anything (a broken symlink included) is at `path`.
fn exists(path: &Path) -> bool {
    std::fs::symlink_metadata(path).is_ok()
}

fn existing(paths: &PathPolicy, absolute: &Path) -> Result<std::fs::Metadata> {
    std::fs::symlink_metadata(absolute).map_err(|e| if e.kind() == std::io::ErrorKind::NotFound { CtxError::NotFound(paths.relative(absolute)) } else { CtxError::from(e) })
}

/// A rename that only changes the name's case: on a case-insensitive
/// filesystem the destination then "exists" and is the source itself.
fn is_case_rename(from: &Path, to: &Path) -> bool {
    from != to && from.parent() == to.parent() && from.file_name().map(|n| n.to_string_lossy().to_lowercase()) == to.file_name().map(|n| n.to_string_lossy().to_lowercase())
}

/// `name copy.ext`, `name copy 2.ext`, … beside `source`: the first that is free.
fn copy_destination(source: &Path) -> PathBuf {
    let parent = source.parent().unwrap_or_else(|| Path::new(""));
    let name = source.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    // A dotfile's name is all stem (`.env` → `.env copy`); folders keep their dots.
    let (stem, extension) = match name.rfind('.') {
        Some(dot) if dot > 0 && !source.is_dir() => (&name[..dot], &name[dot..]),
        _ => (name.as_str(), ""),
    };
    (1u32..)
        .map(|n| parent.join(if n == 1 { format!("{stem} copy{extension}") } else { format!("{stem} copy {n}{extension}") }))
        .find(|candidate| !exists(candidate))
        .expect("an unused name exists")
}

/// Copies a file, a symlink (as a link) or a folder with everything in it.
fn copy_entry(from: &Path, to: &Path) -> Result<()> {
    let meta = std::fs::symlink_metadata(from)?;
    if meta.file_type().is_symlink() {
        let target = std::fs::read_link(from)?;
        #[cfg(unix)]
        std::os::unix::fs::symlink(&target, to)?;
        #[cfg(not(unix))]
        {
            // Creating links needs a privilege on Windows: copy what it points at.
            let _ = target;
            if from.is_dir() {
                return copy_dir(from, to);
            }
            std::fs::copy(from, to)?;
        }
        Ok(())
    } else if meta.is_dir() {
        copy_dir(from, to)
    } else {
        std::fs::copy(from, to)?;
        Ok(())
    }
}

fn copy_dir(from: &Path, to: &Path) -> Result<()> {
    std::fs::create_dir(to)?;
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        copy_entry(&entry.path(), &to.join(entry.file_name()))?;
    }
    Ok(())
}

impl Server {
    /// Tells the index about entries that appeared, moved or went away
    /// (best effort, as after `file/write`).
    fn reindex(project: &super::Project, paths: &[PathBuf], method: &str) {
        if let Err(e) = project.ctx.indexer.update_paths(paths) {
            tracing::warn!(error = %e, method, "incremental index update failed");
        }
    }

    /// A new empty file, or a folder with `directory`; parent folders are
    /// created. Something already at the path is a `conflict`.
    pub(super) async fn file_create(&self, params: FileCreateParams) -> RpcResult<Value> {
        let project = self.project(&params.project_id)?;
        let entry = blocking(move || {
            let paths = project.ctx.policy.paths();
            let absolute = resolve_entry(paths, &params.path)?;
            let relative = paths.relative(&absolute);
            if exists(&absolute) {
                return Err(CtxError::Conflict(format!("{relative} already exists")));
            }
            if params.directory {
                std::fs::create_dir_all(&absolute)?;
            } else {
                if let Some(parent) = absolute.parent() {
                    std::fs::create_dir_all(parent)?;
                }
                std::fs::OpenOptions::new().write(true).create_new(true).open(&absolute)?;
                Self::reindex(&project, &[absolute], "file/create");
            }
            Ok(FileEntryResult { path: relative, is_dir: params.directory })
        })
        .await?;
        to_value(&entry)
    }

    /// Renames or moves a file or folder. An existing destination is a
    /// `conflict` (nothing is replaced), except a change of the name's case.
    pub(super) async fn file_move(&self, params: FileMoveParams) -> RpcResult<Value> {
        let project = self.project(&params.project_id)?;
        let entry = blocking(move || {
            let paths = project.ctx.policy.paths();
            let from = resolve_entry(paths, &params.from)?;
            let to = resolve_entry(paths, &params.to)?;
            let meta = existing(paths, &from)?;
            let is_dir = meta.is_dir();
            let relative = paths.relative(&to);
            if from == to {
                return Ok(FileEntryResult { path: relative, is_dir });
            }
            if is_dir && to.starts_with(&from) {
                return Err(CtxError::InvalidArgument(format!("{} cannot be moved into itself", paths.relative(&from))));
            }
            if exists(&to) && !is_case_rename(&from, &to) {
                return Err(CtxError::Conflict(format!("{relative} already exists")));
            }
            if let Some(parent) = to.parent() {
                std::fs::create_dir_all(parent)?;
            }
            std::fs::rename(&from, &to)?;
            Self::reindex(&project, &[from, to], "file/move");
            Ok(FileEntryResult { path: relative, is_dir })
        })
        .await?;
        to_value(&entry)
    }

    /// Copies a file or folder to `to`, or without it to `name copy.ext`
    /// beside the original (Duplicate). An existing destination is a `conflict`.
    pub(super) async fn file_copy(&self, params: FileCopyParams) -> RpcResult<Value> {
        let project = self.project(&params.project_id)?;
        let entry = blocking(move || {
            let paths = project.ctx.policy.paths();
            let from = resolve_entry(paths, &params.from)?;
            let meta = existing(paths, &from)?;
            let is_dir = meta.is_dir();
            let to = match params.to.as_deref() {
                Some(to) => resolve_entry(paths, to)?,
                None => copy_destination(&from),
            };
            let relative = paths.relative(&to);
            if exists(&to) {
                return Err(CtxError::Conflict(format!("{relative} already exists")));
            }
            if is_dir && to.starts_with(&from) {
                return Err(CtxError::InvalidArgument(format!("{} cannot be copied into itself", paths.relative(&from))));
            }
            if let Some(parent) = to.parent() {
                std::fs::create_dir_all(parent)?;
            }
            copy_entry(&from, &to)?;
            Self::reindex(&project, &[to], "file/copy");
            Ok(FileEntryResult { path: relative, is_dir })
        })
        .await?;
        to_value(&entry)
    }

    /// Deletes a file, or a folder with everything in it, for good (the
    /// app moves local files to the Trash itself and asks before this).
    pub(super) async fn file_delete(&self, params: FileDeleteParams) -> RpcResult<Value> {
        let project = self.project(&params.project_id)?;
        let entry = blocking(move || {
            let paths = project.ctx.policy.paths();
            let absolute = resolve_entry(paths, &params.path)?;
            let meta = existing(paths, &absolute)?;
            let is_dir = meta.is_dir();
            if is_dir {
                std::fs::remove_dir_all(&absolute)?;
            } else {
                std::fs::remove_file(&absolute)?;
            }
            let relative = paths.relative(&absolute);
            Self::reindex(&project, &[absolute], "file/delete");
            Ok(FileEntryResult { path: relative, is_dir })
        })
        .await?;
        to_value(&entry)
    }
}
