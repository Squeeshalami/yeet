# yeet

`yeet` is a dead simple Linux command-line tool for finding and
terminating an application together with its child processes.

Instead of looking up a PID manually, you search by process or application
name, choose a result, inspect the full process tree, and confirm before
anything is terminated.

```text
$ yeet firefox
Search: firefox

#  Target   PID   Procs  Memory     State
1  firefox  8421  12     1.4 GiB    -

Select target: 1

Target 1: firefox  pid=8421  signal=SIGTERM  processes=12  mem=1.4 GiB
8421 firefox  mem=420.0 MiB
  8470 firefox  mem=180.2 MiB
  ...

Yeet tree? [y/N] y
Sent SIGTERM to 12/12 processes.
```

> [!WARNING]
> `yeet` sends signals to running processes. Always review the selected process
> tree before confirming. Unsaved application data may be lost, especially
> when using `--force`.

## What it is useful for

`yeet` is intended for quickly closing applications that:

- are frozen or no longer responding;
- have several worker, renderer, or helper processes;
- are difficult to identify in `ps`, `top`, or `htop`;
- are running inside Flatpak;
- need their entire process tree stopped rather than only one PID.

By default, `yeet` sends `SIGTERM`, allowing the application a chance to shut
down cleanly. The `--force` option sends `SIGKILL` when a process cannot be
stopped normally.

## Requirements

- Linux with a mounted `/proc` filesystem
- [Zig](https://ziglang.org/download/) 0.16.0 or newer
- Permission to signal the selected processes
- `flatpak` on `PATH` when terminating Flatpak applications

`yeet` reads Linux-specific process information from `/proc`, so it does not
currently support macOS or Windows.

## Build

Clone the repository and build an optimized binary:

```sh
git clone https://github.com/Squeeshalami/yeet.git
cd yeet
zig build -Doptimize=ReleaseSafe
```

The binary will be created at:

```text
zig-out/bin/yeet
```

Run it directly:

```sh
./zig-out/bin/yeet firefox
```

Or install it somewhere on your `PATH`:

```sh
install -Dm755 zig-out/bin/yeet ~/.local/bin/yeet
```

Make sure `~/.local/bin` is included in your `PATH`.

## Usage

```text
Usage:
  yeet [options] <process-name>

Options:
  -a, --all      Show all top-level matches, including helper processes
  -f, --force    Send SIGKILL instead of SIGTERM
  -h, --help     Show the help message
```

Examples:

```sh
# Find and gracefully terminate a Firefox process tree
yeet firefox

# Include helper and renderer processes as separate selectable results
yeet --all chrome

# Forcefully terminate the selected process tree
yeet --force discord

# Run through the Zig build system without installing
zig build run -- firefox
```

At the selection prompt, enter a result number and press Enter. Press Enter
without a number, send EOF, or press Escape to cancel. The final confirmation
accepts `y` or `yes`; every other response cancels the operation.

## How it works

1. **Scans processes** - `yeet` walks `/proc` and reads each process's name,
   parent PID, resident memory usage, and state.
2. **Matches the query** - process names are compared case-insensitively using
   exact, prefix, substring, and anchored subsequence matching. Better matches
   are shown first.
3. **Builds process trees** - parent and child relationships are reconstructed
   from process IDs. A matching child is not shown separately when one of its
   matching ancestors is already a target.
4. **Filters noisy results** - common helper names such as renderers, zygotes,
   crash handlers, and GPU processes are hidden when a normal top-level match
   exists. Use `--all` to include them.
5. **Shows a preview** - up to ten top-level targets are listed with their PID,
   total process count, combined resident memory, and notable states such as
   `blocked`, `stopped`, or `zombie`.
6. **Requests confirmation** - after a target is selected, `yeet` prints the
   complete process tree before asking for confirmation.
7. **Terminates children first** - process trees are signalled from the leaves
   back to the root. `SIGTERM` is used by default and `SIGKILL` with `--force`.

### Flatpak support

For each process, `yeet` checks `/proc/<pid>/root/.flatpak-info`. When it finds
a Flatpak application ID, matching also considers both the full ID and its
display name. For example, a query for `discord` can match
`com.discordapp.Discord`.

After confirmation, Flatpak targets are terminated with:

```sh
flatpak kill <application-id>
```

If that command is unavailable or fails, `yeet` falls back to signalling the
selected process tree directly.

## Development

Run all module tests:

```sh
zig build test
```

Build and run a development version:

```sh
zig build run -- <process-name>
```

Source layout:

```text
src/main.zig          Command-line argument parsing and entry point
src/proc.zig          Process scanning and termination workflow
src/proc_fs.zig       Linux /proc file parsing
src/proc_match.zig    Search scoring and helper-process detection
src/proc_tree.zig     Process-tree construction and traversal
src/proc_display.zig  Tables, summaries, and process-tree previews
src/proc_input.zig    Interactive terminal input
src/proc_types.zig    Shared process types and formatting
```
