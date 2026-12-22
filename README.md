# Radiance Shell

# PLEASE NOTE: THIS IS NOT AN OPERATING SYSTEM, JUST A SHELL!

Radiance Shell is an interactive UNIX-like shell for CC:Tweaked. It features command history, shell scripts, an advanced input line editor, the ability to open Lua REPL sessions, and a terminal with scrollback.

## Installation

Download the installer for the `alpha` branch:

```sh
wget https://raw.githubusercontent.com/yakiecho/cc-radiance-shell/alpha/install.lua install.lua
```

The shell entry point and command loop are in `rshell.lua`; reusable parser, editor, completion, storage, filesystem, arithmetic and archive code is kept in `radiance-shell/core/` and `radiance-shell/archive/`. During installation, the installer prepends its startup code to `startup.lua`, if the file exists. During uninstallation, the previous `startup.lua` is restored.

## Starting the shell

The shell starts automatically on startup. Press **Ctrl+R** to open another shell instance, or run it with:

```sh
rshell
```

Use `help` to view the list of commands, and `help <command>` to get help for a specific command. Run `selftest` to execute the built-in checks.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| Ctrl+A / Ctrl+E | Move the cursor to the beginning / end of the line |
| Ctrl+Left / Ctrl+Right | Move the cursor backward / forward by one word |
| Shift+Left / Shift+Right | Select text in the input field |
| Ctrl+U / Ctrl+K | Delete text from the cursor to the beginning / end of the line |
| Ctrl+W | Delete the previous word |
| Ctrl+Y | Insert the last cut or copied text |
| Ctrl+T | Swap adjacent characters |
| Ctrl+D | Delete the character under the cursor |
| Ctrl+V | Paste text from the CC:Tweaked clipboard |
| Ctrl+Shift+V | Paste text from the Radiance Shell clipboard |
| Ctrl+C | Copy selected text to the Radiance Shell clipboard |
| Tab | Accept the selected suggestion |
| Left / Right | Switch between suggestions |
| Ctrl+N | Go to the next suggestion |
| Ctrl+P | Show or hide the suggestions panel |
| PageUp / PageDown | Scroll shell and Lua REPL output backward / forward |
| Mouse wheel | Scroll shell and Lua REPL output |
| Ctrl+Z | Force-stop the running program |

In the command prompt, suggestions appear as soon as you start typing. There is also an additional panel on the right, which is hidden by default. Press **Ctrl+P** to show or hide it. If multiple suggestions are found for a command, the left and right arrow keys let you switch between them, while **Tab** selects the current suggestion. The selected option is also highlighted in gray, regardless of whether the panel is visible. The `[_]` indicator in the bottom-right corner of the screen shows the total number of available suggestions.

## Clipboard

Press **Ctrl+V** to paste text. The text is inserted at the current cursor position.

Right-clicking copies the selected text.
If you select text with the left mouse button and then press the right mouse button or **Ctrl+C**, the selected text will be copied.
The following commands are also available:

- `clip` displays the contents.
- `clip set <text>` manually sets the contents.
- `clip clear` clears the contents.
- `clip log` appends the contents to a file named `clipboard.log` in the current directory.

The internal clipboard is stored in `/usr/lib/radiance-shell/history/clipboard`.
It is not linked to the client clipboard.

## Shell language

The command interpreter supports command lists and basic shell scripting constructs. For example:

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

The following constructs are supported:

- `;`, `&&`, and `||` with the same semantics as in UNIX-like shells: sequential execution, AND, and conditional execution depending on the result of the previous command.
- Local environment variables: `NAME=value`.
- Exported environment variables: `export NAME=value`.
- Environment variable expansion: `%NAME%`, `$NAME`, `${NAME}`.
- Arithmetic expressions: `$((expression))`.
- Command substitution: `$(command)`.
- Conditional constructs: `if`, `elif`, `else`, `fi`.
- `for` and `while` loops, including the `break` and `continue` statements.
- Functions: `name() { ... }` or `function name() { ... }`.
- Positional parameters: `$0`, `$1`, `$#`, `$@`, and `$*`.
- Exit status: `$?`; the `test` and `[` commands (supporting string, numeric, and file checks).
- Output redirection: `>` (create a file or clear an existing one) and `>>` (append data to the end of a file).
- Exit status: command results are normalized to the range `0..255`. The previous status is available through `$?`.

```sh
help > somefile.txt
echo texttexttext >> system.log
cat source.lua > source_copy.txt
```

Environment variables are highlighted while typing. Defined variables appear in cyan, while unknown names appear in yellow. You can also use the `%NAME%` syntax. For example:

```text
justexample = "%USER%@%HOSTNAME%:%PWD% "
```

Environment variables are stored in the `config.cfg` file. A move to a `.env` file and the addition of encryption are planned for the future. A command prefix such as `NAME=value command` sets the variable only for that command and its child process.

## File utilities

Radiance Shell includes a set of small utilities:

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

- `less` displays a text file page by page.
- `paste` combines files line by line, separating the data with tab characters.
- `mktemp` creates a unique temporary file.
- `file` identifies common binary signatures, directory types, and text files.
- `hexdump` displays byte offsets, their hexadecimal values, and the corresponding ASCII characters.
- `links` extracts HTTP and HTTPS URLs from text files and HTML.
- `basename` and `dirname` print path components.
- `tree` lists directory contents recursively, with a depth limit to avoid runaway traversal.
- `du` reports file and directory sizes. Use `-h` for human-readable units, `-a` for individual files, or `-s` for a summary.
- `head -n 5 file` reads the first five lines. `tail -n 5 file` reads the last five lines while retaining only the requested number of lines in memory.
- `mkdir -p a/b` creates parent directories; `mkdir -v a b` reports created directories. `rmdir a b` removes multiple empty directories.

## Lua REPL

Enter `lua` to open the Lua REPL environment.

- Expression results are displayed automatically.
- Tables are displayed in a convenient sorted format.
- The result of the previous expression is available through the `_` variable.
- Multi-line expressions and functions are supported.
- REPL command history is stored separately from the shell command history.
- Lua keywords, strings, numbers, and comments are syntax-highlighted.

## Terminal and utilities

External programs run in a separate terminal window buffer. There are still a few bugs in this area. When a program finishes, regardless of its result, Radiance Shell restores the terminal to its original state and preserves the scrollback history. Output from external programs is added to this history as it appears.

Other features include command aliases, a customizable prompt, and file utilities such as `basename`, `dirname`, `tree`, `du`, `find`, `grep`, `head`, `tail`, `wc`, `sort`, `uniq`, `cut`, `diff`, and `stat`. `tree` lists a directory recursively; `du` reports file and directory sizes.

### TinyArc archives

TinyArc, a custom mini archiver based on LZ77, is built directly into Radiance Shell as the `ta` command.

```sh
ta pack <file|dir> <archive.ta>
ta unpack <archive.ta> <dir>
```

Before writing files, the extraction program validates the archive structure. Existing files will be overwritten!

## Uninstallation

```sh
install uninstall
```
