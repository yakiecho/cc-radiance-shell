# Radiance Shell

# ITS NOT AN OS, ITS A SHELL!!!

Radiance Shell is an interactive UNIX-like shell with a lot of functions. For example command history, shell scripting, Readline support, a Lua REPL (several) and a scrollback terminal.

## Installation

```sh
wget https://raw.githubusercontent.com/yakiecho/cc-radiance-shell/main/install.lua install.lua
```

`rshell.lua` contains whole code. It's all in one. `init.lua` handles startup, the cmd-path and hotkeys.

The installer creates `/startup.lua` if it's not exist. If exist, then it's ads `init.lua` into head of `/startup.lua`.

## Starting the shell

The shell starts automatically. **Ctrl+R** to open another shell, or run via:

```sh
rshell
```

Use `help` for the command list and `help <command>` for the exact one.

## Hotkeys shortcuts

| Shortcut | Action |
| --- | --- |
| Ctrl+A / Ctrl+E | Move to the start / end of the line |
| Ctrl+Left / Ctrl+Right | Move by word|
| Alt+B / Alt+F | Move backward / forward by word|
| Shift+Left / Shift+Right | Select text in the input line|
| Ctrl+U / Ctrl+K | Delete to the start / end of the line |
| Ctrl+W | Delete the previous word|
| Ctrl+Y | Insert the last killed or copied text|
| Ctrl+T | Swap adjacent characters|
| Ctrl+D | Delete the character under the cursor|
| Ctrl+V | Paste from the CC:Tweaked client clipboard |
| Ctrl+Shift+V | Paste from Radiance Shell's internal clipboard|
| Ctrl+C | Copy selected input or scrollback text to the internal clipboard |
| Tab | Accept the selected command or argument suggestio|
| Left / Right | Cycle through command and argument suggestions when multiple matches exist |
| Ctrl+N | Cycle forward through completion suggestions|
| Ctrl+P | Toggle the suggestions panel at the main shell prompt; cycle backward in the Lua REPL |
| PageUp / PageDown (Lua REPL) | Scroll backward / forward through REPL output |
| Mouse wheel (Lua REPL) | Scroll through REPL output |
| Home / End | Move to the start / end of the input line |

In the main command line, a panel of suggested options appears as soon as you start typing. There is also an additional slide-out panel on the right, which is hidden by default; use **Ctrl+P** to show or hide it. If multiple options are found for a command, the left and right arrow keys allow you to cycle through them, while the **Tab** key selects the current option. The selected option is also highlighted in gray within the input line—regardless of whether the panel is visible or not. In the bottom-right corner of the screen, an `[N]` indicator shows the total number of available options. In the Lua REPL environment, the **Ctrl+P** key is used to select the previous completion option.

The same line editor is used in both the shell and the Lua REPL. The global `read()` function has been replaced!

## Clipboard 

In CC:Tweaked, pasting is handled via the **Ctrl+V** key combination. The text is inserted at the cursor's current position.

There is also an internal clipboard:
- Right-clicking copies the entire line.
- Selecting text with the left mouse button followed by a right-click (or pressing **Ctrl+C**) copies the selected portion.
- The `clip` command displays the contents of the clipboard.
- `clip set <text>` allows you to manually set the clipboard content.
- `clip clear` clears the clipboard.
- `clip log` appends the clipboard content to a file named `clipboard.log` in the current directory (useful for debugging, as you cannot copy directly to the Windows clipboard).
- The **Ctrl+Shift+V** key combination pastes the contents of the internal clipboard.
- The **Ctrl+Y** key combination pastes the most recently deleted (cut) or copied fragment.

The internal clipboard is saved in the file `/usr/lib/radiance-shell/history/clipboard`. This clipboard is independent of the Minecraft client's clipboard and is not synchronized across different tabs!

## Shell language

The command interpreter supports command lists and basic shell scripting. For example:

```sh
echo first; echo second
mkdir /tmp/demo && echo created || echo failed

NAME=Radiance
echo %NAME%
echo $NAME
echo ${NAME}

export COUNT=3
echo $((COUNT * 2))
echo $(echo generated)

if test "$COUNT" -gt 2; then
  echo "large"
elif test "$COUNT" -eq 2; then
  echo "two"
else
  echo "small"
fi

for item in alpha beta gamma; do
  echo $item
done

while test "$COUNT" -gt 0; do
  echo "$COUNT"
  COUNT=$((COUNT - 1))
done

greet() {
  echo "Hello, $1"
}
greet world
```

Supported constructs:
- `;`, `&&`, and `||` (with the same semantics as in Unix-like shells: sequential execution, AND, and conditional execution based on success/false).
- Local environment variables: `NAME=value`.
- Exported environment variables: `export NAME=value`.
- Environment variable substitution: `%NAME%`, `$NAME`, `${NAME}`.
- Arithmetic expressions: `$((expression))`.
- Command substitution: `$(command)`.
- Conditional constructs: `if`, `elif`, `else`, `fi`.
- `for` and `while` loops, including `break` and `continue` statements.
- Functions: `name() { ... }` or `function name() { ... }`.
- Positional parameters: `$0`, `$1`, `$#`, `$@`, and `$*`.
- Exit status: `$?`; `test` and `[` commands (supporting string, numeric, and file checks).
- Output redirection: `>` (create or truncate a file) and `>>` (append data to a file).
- Files with `.sh` and `.shell` extensions, as well as "shebang" support (e.g., `#!/usr/bin/env sh` or `#!/usr/bin/env lua`). (currently with useless, implemented on future expansion in mind)

```sh
help > somefile.txt
echo texttexttext >> system.log
cat source.lua > source_copy.txt
```

This is a compact shell language for Radiance Shell, not a complete POSIX/Bash implementation. Pipelines and input redirection are not implemented. Output redirection works with built-in commands and external Lua programs.

Environment variables are highlighted while typing. Defined variables appear cyan; unknown names appear yellow. The prompt can also use `%NAME%`. For example:

```text
justexample = "%USER%@%HOSTNAME%:%PWD% "
```

Exported variables are stored in `config.cfg` (in fiture will be .env file and encryption (mb)). A command prefix such as `NAME=value command` applies only to that command and its child process.

## File utils

Radiance Shell includes a set of small tools:

```sh
less -N startup.lua
paste a.txt b.txt
paste -s -d , values.txt
mktemp
mktemp -d /tmp/work.XXXXXX
file startup.lua image.png data.bin
hexdump -C image.png
hexdump -s 16 -n 64 data.bin
links -u -n index.html
```

- `less` allows you to view a text file one page at a time. Use the arrow keys, PageUp, PageDown, Home, End, or `q`.
- `paste` merges files line by line, separating the data with tab characters; the `-d` option allows you to specify a delimiter, while `-s` enables sequential mode (combining the contents of each file into a single line).
- `mktemp` creates a unique temporary file. The `-d` option allows for the creation of a temporary directory; you can use `XXXXXX` within filename templates.
- `file` identifies common binary signatures, directory types, and text files. It serves as a basic classifier, with more advanced functionality to follow.
- `hexdump` displays byte offsets, their hexadecimal values, and the corresponding ASCII characters. The `-s` and `-n` parameters allow you to select a specific range of data.
- `links` extracts URLs (HTTP and HTTPS) from text and HTML files. The `-u` option removes duplicates, while `-n` adds the line numbers where the links were found.

## Lua REPL

Run `lua` to open an enhanced REPL environment for the Lua language.

- Expression results are displayed automatically.
- Tables are presented in a readable, sorted format; circular reference detection is included.
- The result of the previous expression is accessible via the `_` variable.
- Multi-line expressions and functions are supported.
- Command history is maintained separately from the shell's own command history.
- Lua keywords, strings, numbers, and comments feature syntax highlighting.
- The REPL utilizes the CraftOS environment and API.

## Terminal and Utilities

External programs run in a separate terminal window buffer (there'r still a few bugs). Once a program finishes—regardless of whether it succeeded or failed Radiance Shell restores the terminal to its original state while preserving the scrollback history. Output from external programs is appended to this history as it is generated.

Other features include support for aliases, a customizable prompt, various file and text processing utilities (`find`, `grep`, `head`, `tail`, `wc`, `sort`, `uniq`, `cut`, `diff`, `du`, `stat`), and support for TinyArc archives (based on LZ77) (will add other's later).

### TinyArc archives

TinyArc (based on LZ77) is embedded directly in Radiance Shell as the `ta` command. It does not need a separate Lua program in `PATH`.

```sh
ta pack <file|dir> <archive.ta>
ta unpack <archive.ta> <dir>
```

TinyArc archives use the `.ta` file extension. The `pack` command can be used to archive either an individual file or an entire directory. When a single file is packed, its original name is preserved, and upon extraction to a target directory, the file is restored with that same name. Archives containing directories preserve the structure of nested files, binary data, and empty folders. In both cases, compression is applied using a mechanism that references previously encountered data segments. The archive format is unique to TinyArc and is incompatible with TAR, ZIP, or other archiving formats!!!

Before writing any files, the extraction program validates the archive's structure. It rejects invalid references (such as those pointing outside the available data), improper offset values, unsafe item names, and any attempts to access locations outside the target directory (path traversal). Existing files in the target directory may be overwritten!

## Uninstallation

```sh
install uninstall
```

The uninstaller removes the startup entry and application executables. 
Also restores the previous startup file and keeps `config.cfg` and command history.
