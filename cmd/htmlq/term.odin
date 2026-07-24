package main

/*
	Minimal terminal layer for interactive mode (macOS / Linux).

	All interaction goes through /dev/tty: the keyboard may not be stdin
	(the HTML often arrives there) and stdout must stay clean for the
	final result.
*/

import "core:c"
import "core:sys/posix"

TERM_SUPPORTED :: ODIN_OS == .Darwin || ODIN_OS == .Linux

when TERM_SUPPORTED {
	ENTER_ALT_SCREEN :: "\x1b[?1049h"
	LEAVE_ALT_SCREEN :: "\x1b[?1049l"
	HIDE_CURSOR :: "\x1b[?25l"
	SHOW_CURSOR :: "\x1b[?25h"
	CURSOR_HOME :: "\x1b[H"
	CLEAR_LINE_RIGHT :: "\x1b[K"
	CLEAR_BELOW :: "\x1b[J"

	foreign import libc "system:c"

	@(private = "file")
	Winsize :: struct {
		ws_row:    u16,
		ws_col:    u16,
		ws_xpixel: u16,
		ws_ypixel: u16,
	}

	when ODIN_OS == .Darwin {
		@(private = "file")
		TIOCGWINSZ :: 0x40087468
	} else {
		@(private = "file")
		TIOCGWINSZ :: 0x5413
	}

	foreign libc {
		@(private = "file")
		ioctl :: proc(fd: c.int, request: c.ulong, #c_vararg args: ..any) -> c.int ---
	}

	Term :: struct {
		fd:    posix.FD,
		saved: posix.termios,
	}

	Key_Kind :: enum {
		None, // unrecognized input; ignore
		Char, // printable ASCII, in Key.ch
		Enter,
		Backspace,
		Escape,
		Ctrl_C,
		Ctrl_U,
		Up,
		Down,
	}

	Key :: struct {
		kind: Key_Kind,
		ch:   byte,
	}

	// term_open opens /dev/tty, disables echo and canonical line buffering,
	// and switches to the alternate screen. Call term_close to restore.
	term_open :: proc() -> (t: Term, ok: bool) {
		t.fd = posix.open("/dev/tty", {.RDWR})
		if t.fd < 0 {
			return
		}
		if posix.tcgetattr(t.fd, &t.saved) != .OK {
			posix.close(t.fd)
			return
		}

		raw := t.saved
		raw.c_lflag -= {.ECHO, .ICANON}
		if posix.tcsetattr(t.fd, .TCSANOW, &raw) != .OK {
			posix.close(t.fd)
			return
		}

		term_write(&t, ENTER_ALT_SCREEN + HIDE_CURSOR)
		return t, true
	}

	// term_close restores the terminal state saved by term_open.
	term_close :: proc(t: ^Term) {
		term_write(t, SHOW_CURSOR + LEAVE_ALT_SCREEN)
		posix.tcsetattr(t.fd, .TCSANOW, &t.saved)
		posix.close(t.fd)
	}

	term_write :: proc(t: ^Term, s: string) {
		posix.write(t.fd, raw_data(s), c.size_t(len(s)))
	}

	// term_size returns the terminal dimensions, defaulting to 80x24 when
	// the ioctl fails.
	term_size :: proc(t: ^Term) -> (rows, cols: int) {
		ws: Winsize
		if ioctl(c.int(t.fd), TIOCGWINSZ, &ws) == 0 && ws.ws_row > 0 && ws.ws_col > 0 {
			return int(ws.ws_row), int(ws.ws_col)
		}
		return 24, 80
	}

	// term_read_key blocks for one keypress. A lone ESC byte is the Escape
	// key; ESC [ A/B are the arrow keys.
	term_read_key :: proc(t: ^Term) -> Key {
		b: [1]byte
		if posix.read(t.fd, raw_data(b[:]), 1) != 1 {
			// EOF or read error on the tty: treat as abort, never busy-loop.
			return Key{kind = .Ctrl_C}
		}

		switch b[0] {
		case 0x03:
			return Key{kind = .Ctrl_C}
		case 0x15:
			return Key{kind = .Ctrl_U}
		case '\r', '\n':
			return Key{kind = .Enter}
		case 0x7f, 0x08:
			return Key{kind = .Backspace}
		case 0x1b:
			if !term_pending_input(t) {
				return Key{kind = .Escape}
			}
			seq: [2]byte
			if posix.read(t.fd, raw_data(seq[:1]), 1) != 1 || seq[0] != '[' {
				return Key{kind = .Escape}
			}
			if posix.read(t.fd, raw_data(seq[1:]), 1) != 1 {
				return Key{kind = .Escape}
			}
			switch seq[1] {
			case 'A':
				return Key{kind = .Up}
			case 'B':
				return Key{kind = .Down}
			}
			return Key{kind = .None}
		case:
			if b[0] >= 0x20 && b[0] < 0x7f {
				return Key{kind = .Char, ch = b[0]}
			}
			return Key{kind = .None}
		}
	}

	@(private = "file")
	term_pending_input :: proc(t: ^Term) -> bool {
		fds := [1]posix.pollfd{{fd = t.fd, events = {.IN}}}
		return posix.poll(raw_data(fds[:]), 1, 0) > 0
	}
}
