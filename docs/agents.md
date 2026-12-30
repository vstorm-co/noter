# Terminal and agents

⇧⌘T opens a terminal next to the note. Noter looks for Claude Code, Codex and Gemini CLI on your Mac and offers those
it finds, along with a plain terminal. They start in the folder of the current note.

## Review what an agent changed

Noter saves a version of every note before a tool starts. While it works, the panel lists changed notes. For each one
you can see the difference and undo it, or keep all changes.

In the open note, new and changed lines are tinted for about two seconds.

The list covers everything that changed in that time, including your own edits in other programs.

!!! warning "The folder is a starting point, not a limit"

    A tool in the terminal can reach whatever your user account can, the same as in Terminal. What it sends to its
    provider depends on that tool. Undo in Noter covers notes only.

## Give agents your notes

Noter comes with an MCP server, so an agent can use your notes from any folder. Open **Settings › General › AI agents**,
copy the command for Claude Code, Codex or Gemini CLI and run it once in a terminal. The command names the notes folder
that is open now; copy it again if you move the folder or Noter.

| An agent can | It cannot |
|---|---|
| search, list and read notes, and see what links to them | delete or rename notes |
| create a note, change one passage, add to the end | open files that are not notes, hidden files or other folders |
| list, add and complete dated tasks | overwrite a note that changed in the meantime |

Noter does not have to be open. Its history keeps the text from before the change. With **Reading only**, the copied
command leaves out everything that writes.

The notes an agent reads go to its provider. Text in a note can also try to give the agent orders, for example in an
article you saved, so look at what it wants to do before you agree.

For another client, use the program `Noter.app/Contents/Helpers/noter-mcp` with the notes folder as its argument. It
speaks MCP on standard input and output, versions 2024-11-05 to 2026-07-28.
