import { choose } from '../../components/dialogs'

/** What the user chose about unsaved edits (Esc cancels). */
export type SaveChoice = 'save' | 'dontSave' | 'cancel'

export interface SaveChangesOptions {
  /** "Save changes to main.rs?". */
  title: string
  message: string
  /** "Save", or "Save All" for several files. */
  saveLabel: string
}

/** The question `closeDocument` / `closeDocuments` (state/editor.ts) ask before edits are lost. */
export async function askToSaveChanges({ title, message, saveLabel }: SaveChangesOptions): Promise<SaveChoice> {
  const choice = await choose<SaveChoice>({
    title,
    message,
    buttons: [
      { label: 'Don’t save', destructive: true, value: 'dontSave' },
      { label: saveLabel, value: 'save' },
    ],
  })
  return choice ?? 'cancel'
}
