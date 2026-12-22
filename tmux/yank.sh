#!/bin/sh
# Copy a tmux selection to the tmux buffer and the system clipboard. If the pane runs
# Claude Code, first undo the hard wraps its TUI adds (falls back to the text as is).
# stdin: the selection, $1: the pane's tty, $2: the pane's directory
PATH="$HOME/.cargo/bin:$PATH"
text=$(cat; printf x) # the x keeps trailing newlines
text=${text%x}

# claude in the foreground of the pane, started directly or through node
if ps -t "${1#/dev/}" -o stat=,args= | grep -Eq '^[^ ]*\+[^ ]* +([^ ]*node +)?([^ ]*/)?claude( |$)'; then
  original=$(cd "$2" && printf '%s' "$text" | ccyank) && text=$original
fi

printf '%s' "$text" | tmux load-buffer -
printf '%s' "$text" | xclip -in -selection clipboard >/dev/null 2>&1 ||
  printf '%s' "$text" | tmux load-buffer -w - # no xclip or no display: let the terminal do it
