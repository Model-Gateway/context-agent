// The buttons that open the menus of
// apps/macos/ContextAgent/Views/Composer/WorkspaceMenus.swift (their lines
// are in state/workspaceMenus.ts).

import { useEffect, useState } from 'react'
import { MenuButton, type MenuButtonProps } from '../../components/Menu'
import { useProjectValue } from '../../state/app'
import { loadBranches } from '../../state/git'
import type { ProjectState } from '../../state/project'
import { branchMenuItems } from '../../state/workspaceMenus'
import { NewBranchSheet } from '../Changes/GitSheets'

export interface BranchMenuProps extends Omit<MenuButtonProps, 'items'> {
  project: ProjectState
}

/// A button that switches the project's branch (`BranchMenu.entries`), with
/// the "New branch…" sheet. Its look is `children`; the other props are
/// `MenuButton`'s. Off while git works.
export function BranchMenu({ project, disabled, onPointerEnter, ...rest }: BranchMenuProps) {
  const [namesBranch, setNamesBranch] = useState(false)
  const branch = useProjectValue(project, (p) => p.branch, null)
  const busy = useProjectValue(project, (p) => p.gitBusy !== null, false)
  // The list has to be there when the menu opens.
  useEffect(() => {
    void loadBranches(project)
  }, [project, branch])
  return (
    <>
      <MenuButton
        {...rest}
        disabled={disabled || busy}
        items={() => branchMenuItems(project, () => setNamesBranch(true))}
        onPointerEnter={(event) => {
          onPointerEnter?.(event)
          void loadBranches(project)
        }}
      />
      <NewBranchSheet project={project} open={namesBranch} onClose={() => setNamesBranch(false)} />
    </>
  )
}
