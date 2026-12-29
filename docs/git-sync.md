# Sync with Git

Git sync is optional. It keeps your notes in a repository you own.

1. Create an empty private repository with your Git host.
2. In Noter, open **Settings → Sync with Git**, paste the address and select **Connect**.
3. Select **Sync** at the bottom of the sidebar, or press ⇧⌘S.

Noter uses the `git` installed on your Mac and the way you already sign in. It stores no passwords or tokens.
If `git` is missing, run `xcode-select --install`.

!!! warning "Not encrypted"

    Whoever can read the repository can read your notes. Use a private repository.

## What a sync does

It commits your changes, downloads the others, merges them and uploads the result. It never force-pushes or rewrites
history. Hooks from the repository are not run.

## Conflicts

When a note changed in both places, Noter shows each place with both texts. The sync finishes when every file is
resolved. **Stop Syncing** returns the notes to the version from this Mac.
