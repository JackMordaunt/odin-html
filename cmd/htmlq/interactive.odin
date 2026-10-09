package main

/*
	Interactive mode: live-query the document as the selector is typed.

	fzf model: the TUI runs on /dev/tty; Enter accepts and the final
	matches print to stdout via the normal output path, Esc/Ctrl-C aborts
	with no output. Empty input behaves like "*".
*/

import "../../tracer"
import html "../../html"
import "core:fmt"
import "core:strings"

when TERM_SUPPORTED {
	// run_interactive drives the live-query TUI, starting from `initial` in
	// the prompt. Returns the accepted selector (cloned; caller owns) and
	// whether the user accepted (Enter) rather than aborted (Esc / Ctrl-C).
	run_interactive :: proc(
		doc: ^html.Document,
		initial: string,
	) -> (selector: string, accepted: bool, term_ok: bool) {
		tracer.zone_scoped("htmlq.interactive")

		t, t_open_ok := term_open()
		if !t_open_ok {
			return "", false, false
		}
		defer term_close(&t)

		input: strings.Builder
		defer strings.builder_destroy(&input)
		strings.write_string(&input, initial)

		// A seed that doesn't compile would leave nothing valid to display;
		// drop it and start from the match-everything prompt.
		seed_it, seed_err := html.query_iter(doc, effective_selector(&input), .Prefix)
		html.query_iter_delete(&seed_it)
		if seed_err.message != "" {
			strings.builder_reset(&input)
		}

		matches: [dynamic]html.Node_Ref
		defer delete(matches)

		// The selector whose matches are currently displayed. Enter accepts
		// THIS, not the raw input: while the input is an invalid partial the
		// screen shows the last valid selector's matches, and finalizing must
		// print exactly what is on screen.
		displayed: strings.Builder
		defer strings.builder_destroy(&displayed)

		valid := true
		scroll := 0

		for {
			// Recompute matches; on an invalid selector keep the last-good
			// list visible (less flicker while typing). Prefix matching keeps
			// matches alive while a name is mid-word.
			{
				ctx := tracer.zone_scoped("htmlq.interactive.recompute")
				sel := effective_selector(&input)
				tracer.zone_text(ctx, sel)
				it, it_err := html.query_iter(doc, sel, .Prefix)
				valid = it_err.message == ""
				if it_err.message == "" {
					strings.builder_reset(&displayed)
					strings.write_string(&displayed, sel)
					clear(&matches)
					for ref in html.next(&it) {
						append(&matches, ref)
					}
				}
				tracer.zone_value(ctx, u64(len(matches)))
			}

			// Live match count as a plot — shows how narrowing/widening the
			// selector affects the result set across the whole session.
			tracer.plot_int("htmlq.matches", i64(len(matches)))

			{
				tracer.zone_scoped("htmlq.interactive.draw")
				draw(&t, doc, strings.to_string(input), matches[:], valid, &scroll)
			}

			// One frame per input/redraw cycle — gives a frame-time graph
			// of interactive responsiveness across the session.
			tracer.frame_mark()

			key := term_read_key(&t)
			switch key.kind {
			case .Char:
				strings.write_byte(&input, key.ch)
				scroll = 0
			case .Backspace:
				if strings.builder_len(input) > 0 {
					strings.pop_byte(&input)
				}
				scroll = 0
			case .Ctrl_U:
				strings.builder_reset(&input)
				scroll = 0
			case .Up:
				scroll -= 1
			case .Down:
				scroll += 1
			case .Enter:
				return strings.clone(strings.to_string(displayed)), true, true
			case .Escape, .Ctrl_C:
				return "", false, true
			case .None:
			}
		}
	}

	@(private = "file")
	effective_selector :: proc(input: ^strings.Builder) -> string {
		sel := strings.trim_space(strings.to_string(input^))
		if sel == "" {
			return "*"
		}
		return sel
	}

	@(private = "file")
	draw :: proc(
		t: ^Term,
		doc: ^html.Document,
		input: string,
		matches: []html.Node_Ref,
		valid: bool,
		scroll: ^int,
	) {
		rows, cols := term_size(t)
		view := rows - 3 // prompt + status + footer
		if view < 1 {
			view = 1
		}

		max_scroll := len(matches) - view
		if max_scroll < 0 {
			max_scroll = 0
		}
		scroll^ = clamp(scroll^, 0, max_scroll)

		frame: strings.Builder
		defer strings.builder_destroy(&frame)

		hunk: strings.Builder
		defer strings.builder_destroy(&hunk)

		strings.write_string(&frame, CURSOR_HOME)

		// Prompt. Typing happens at the end, so when the input overflows the
		// width keep the tail visible and elide the head.
		strings.write_string(&frame, "selector> ")
		avail := cols - len("selector> ") - 2 // cursor block + margin
		if avail < 1 {
			avail = 1
		}
		if len(input) > avail {
			strings.write_string(&frame, "…")
			strings.write_string(&frame, input[len(input) - avail + 1:])
		} else {
			strings.write_string(&frame, input)
		}
		strings.write_string(&frame, "█")
		end_line(&frame)

		// Status, with a marker for matches scrolled off the top.
		if valid {
			strings.write_string(&frame, plural(len(matches), "match", "matches"))
		} else {
			strings.write_string(&frame, "invalid selector (showing last valid matches)")
		}
		if scroll^ > 0 {
			strings.write_string(&frame, fmt.tprintf(" · ↑ %d above", scroll^))
		}
		end_line(&frame)

		// Results. render_preview is byte-budgeted: a match whose subtree is
		// the whole document must not cost more than one display line to
		// serialize, or redraws lag behind typing on large inputs.
		stop := min(scroll^ + view, len(matches))
		for i in scroll^ ..< stop {
			strings.builder_reset(&hunk)
			render_preview(doc, matches[i], &hunk, cols)
			write_truncated(&frame, strings.to_string(hunk), cols - 1)
			end_line(&frame)
		}

		// Footer: how much is out of view. It sits on the last screen row, so
		// no trailing newline — that would scroll the terminal one line and
		// push the prompt off the top.
		hidden := len(matches) - stop
		if hidden > 0 {
			strings.write_string(&frame, "… ")
			strings.write_string(&frame, plural(hidden, "more match", "more matches"))
			strings.write_string(&frame, " (arrow keys scroll)")
			strings.write_string(&frame, CLEAR_LINE_RIGHT)
		}

		strings.write_string(&frame, CLEAR_BELOW)
		term_write(t, strings.to_string(frame))
	}

	// render_preview is a display-only variant of html.render_html with a
	// byte budget: it stops serializing once `limit` bytes are buffered, so
	// previewing a match never costs more than one line's worth of work no
	// matter how large its subtree is. Output may be a truncated fragment.
	@(private = "file")
	render_preview :: proc(doc: ^html.Document, ref: html.Node_Ref, sb: ^strings.Builder, limit: int) {
		if strings.builder_len(sb^) >= limit {
			return
		}
		switch html.node_kind(doc, ref) {
		case .Document, .Fragment:
			it := html.node_children(doc, ref)
			for child in html.next(&it) {
				render_preview(doc, child, sb, limit)
			}
		case .Text:
			write_clipped(sb, html.node_text(doc, ref), limit)
		case .Comment:
			write_clipped(sb, "<!--", limit)
			write_clipped(sb, html.node_text(doc, ref), limit)
			write_clipped(sb, "-->", limit)
		case .Doctype:
			write_clipped(sb, html.node_text(doc, ref), limit)
		case .Processing_Instruction:
			write_clipped(sb, "<?", limit)
			write_clipped(sb, html.node_name(doc, ref), limit)
			write_clipped(sb, " ", limit)
			write_clipped(sb, html.node_text(doc, ref), limit)
			write_clipped(sb, "?>", limit)
		case .Element:
			name := html.node_name(doc, ref)
			write_clipped(sb, "<", limit)
			write_clipped(sb, name, limit)
			for attr in html.node_attrs(doc, ref) {
				write_clipped(sb, " ", limit)
				write_clipped(sb, attr.name, limit)
				if attr.value != "" {
					write_clipped(sb, `="`, limit)
					write_clipped(sb, attr.value, limit)
					write_clipped(sb, `"`, limit)
				}
			}
			write_clipped(sb, ">", limit)

			it := html.node_children(doc, ref)
			for child in html.next(&it) {
				if strings.builder_len(sb^) >= limit {
					return
				}
				render_preview(doc, child, sb, limit)
			}

			write_clipped(sb, "</", limit)
			write_clipped(sb, name, limit)
			write_clipped(sb, ">", limit)
		}
	}

	@(private = "file")
	write_clipped :: proc(sb: ^strings.Builder, s: string, limit: int) {
		remaining := limit - strings.builder_len(sb^)
		if remaining <= 0 {
			return
		}
		strings.write_string(sb, s[:min(len(s), remaining)])
	}

	// write_truncated writes `s` flattened to one line (control bytes become
	// spaces), truncated to `limit` bytes with an ellipsis.
	@(private = "file")
	write_truncated :: proc(frame: ^strings.Builder, s: string, limit: int) {
		written := 0
		for i in 0 ..< len(s) {
			if written >= limit {
				strings.write_string(frame, "…")
				return
			}
			c := s[i]
			if c == '\n' || c == '\r' || c == '\t' {
				c = ' '
			}
			strings.write_byte(frame, c)
			written += 1
		}
	}

	@(private = "file")
	end_line :: proc(frame: ^strings.Builder) {
		strings.write_string(frame, CLEAR_LINE_RIGHT)
		strings.write_string(frame, "\r\n")
	}

	@(private = "file")
	plural :: proc(n: int, one: string, many: string) -> string {
		return fmt.tprintf("%d %s", n, one if n == 1 else many)
	}
}
