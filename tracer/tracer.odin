package tracer

/*
	Thin profiling abstraction for the odin-html library.

	Library code (parser, query, selector) imports this package instead of
	vendor/odin-tracy directly. When TRACY_ENABLE is false (the default),
	every proc compiles to a no-op and there is zero link-time dependency
	on the Tracy shared library — the foreign import is inside a `when`
	block so the linker never sees it.

	When TRACY_ENABLE is true, the foreign import and proc declarations are
	compiled in and the calls forward to the Tracy C API directly.

	Usage:

	    ctx := tracer.zone_begin("parser.parse")
	    defer tracer.zone_end(ctx)
	    tracer.zone_text(ctx, selector)
	    tracer.zone_value(ctx, u64(count))
	    tracer.plot_int("parse.alloc_ns", ns)

	For the common scoped case, zone_scoped provides @(deferred_out) sugar:

	    ctx := tracer.zone_scoped("html.query")  // auto-ends at scope exit

*/

import "base:runtime"

TRACY_ENABLE :: #config(TRACY_ENABLE, false)

// Zone_Handle is an opaque token for an active zone. When Tracy is
// disabled it is a zero-sized value; the compiler elides all uses.
Zone_Handle :: struct {
	id: u32, // 0 when disabled or no zone active
}

// zone_begin starts a named zone. Returns a handle that must be passed to
// zone_end (typically via defer). No-op when TRACY_ENABLE is false.
zone_begin :: #force_inline proc(name: string, loc := #caller_location) -> Zone_Handle {
	when TRACY_ENABLE {
		return _begin(name, loc)
	} else {
		return {}
	}
}

// zone_end ends a zone started by zone_begin. No-op when disabled.
zone_end :: #force_inline proc(ctx: Zone_Handle) {
	when TRACY_ENABLE {
		_end(ctx)
	}
}

// zone_scoped is a convenience that pairs with @(deferred_out=zone_end):
//
//     ctx := tracer.zone_scoped("html.query")
//
// The zone ends automatically at scope exit. Equivalent to:
//
//     ctx := tracer.zone_begin("html.query")
//     defer tracer.zone_end(ctx)
@(deferred_out = zone_end)
zone_scoped :: #force_inline proc(name: string, loc := #caller_location) -> Zone_Handle {
	when TRACY_ENABLE {
		return _begin(name, loc)
	} else {
		return {}
	}
}

// zone_text attaches a text annotation to an active zone. No-op when disabled.
zone_text :: #force_inline proc(ctx: Zone_Handle, text: string) {
	when TRACY_ENABLE {
		_zone_text(ctx, text)
	}
}

// zone_name renames an active zone (overrides the name set at begin time).
// Used by the benchmark harness to label each query zone with its selector.
// No-op when disabled.
zone_name :: #force_inline proc(ctx: Zone_Handle, name: string) {
	when TRACY_ENABLE {
		_zone_name(ctx, name)
	}
}

// zone_value attaches a numeric value to an active zone. No-op when disabled.
zone_value :: #force_inline proc(ctx: Zone_Handle, value: u64) {
	when TRACY_ENABLE {
		_zone_value(ctx, value)
	}
}

// plot_int emits an integer plot point. No-op when disabled.
plot_int :: #force_inline proc(name: string, value: i64) {
	when TRACY_ENABLE {
		_plot_int(name, value)
	}
}

// frame_mark emits a frame marker, delimiting a frame in the Tracy timeline.
// Used by interactive mode to mark each input/redraw cycle. No-op when disabled.
frame_mark :: #force_inline proc() {
	when TRACY_ENABLE {
		_frame_mark()
	}
}

// ---------------------------------------------------------------------------
// Profiled allocator: wraps a backing allocator so every alloc/free is
// visible in Tracy's Memory tab. Only used by entry-point binaries (bench,
// htmlq), not by the library itself. No-op when TRACY_ENABLE is false —
// make_profiled_allocator returns the backing allocator unchanged.
// ---------------------------------------------------------------------------

Profiled_Allocator_Data :: struct {
	backing: runtime.Allocator,
}

// make_profiled_allocator wraps `backing` with Tracy memory tracking.
// When TRACY_ENABLE is false, returns `backing` unchanged (no overhead).
make_profiled_allocator :: proc(
	self: ^Profiled_Allocator_Data,
	backing: runtime.Allocator = context.allocator,
) -> runtime.Allocator {
	when TRACY_ENABLE {
		self.backing = backing
		return runtime.Allocator{data = self, procedure = _alloc_proc}
	} else {
		_ = self
		return backing
	}
}

// ---------------------------------------------------------------------------
// Backend: direct Tracy C API bindings (only compiled when TRACY_ENABLE).
//
// The foreign import and proc declarations are inside this `when` block so
// the linker never sees a dependency on tracy.dylib/.so/.lib when profiling
// is disabled.  This is self-contained — no import of vendor/odin-tracy —
// so the library takes no dependency on the vendor package at all.
//
// Note: `import` cannot appear inside `when`, so runtime is imported
// unconditionally at the top of the file. The cost is zero when TRACY_ENABLE
// is false — the runtime types (Allocator, Allocator_Mode) are used in the
// public Profiled_Allocator_Data / make_profiled_allocator signatures which
// exist in both modes, so the import is needed regardless.
// ---------------------------------------------------------------------------

when TRACY_ENABLE {
	// Foreign library import — only linked when TRACY_ENABLE is true.
	// Path is relative to this source file; the dylib lives in vendor/.
	when ODIN_OS == .Darwin do foreign import tracy "../vendor/odin-tracy/tracy.dylib"
	when ODIN_OS == .Windows do foreign import tracy "../vendor/odin-tracy/tracy.lib"
	when ODIN_OS == .Linux do foreign import tracy "../vendor/odin-tracy/tracy.so"

	// Tracy C API types (mirrors vendor/odin-tracy/bindings.odin but
	// self-contained so this package has no import dependency).
	_Zone_Ctx :: struct {
		id:     u32,
		active: b32,
	}

	@(default_calling_convention = "c")
	foreign tracy {
		___tracy_alloc_srcloc :: proc(line: u32, source: cstring, sourceSz: u64, function: cstring, functionSz: u64) -> u64 ---
		___tracy_emit_zone_begin_alloc :: proc(srcloc: u64, active: b32) -> _Zone_Ctx ---
		___tracy_emit_zone_end :: proc(ctx: _Zone_Ctx) ---
		___tracy_emit_zone_name :: proc(ctx: _Zone_Ctx, txt: cstring, size: u64) ---
		___tracy_emit_zone_text :: proc(ctx: _Zone_Ctx, txt: cstring, size: u64) ---
		___tracy_emit_zone_value :: proc(ctx: _Zone_Ctx, value: u64) ---
		___tracy_emit_plot_int :: proc(name: cstring, val: i64) ---
		___tracy_emit_frame_mark :: proc(name: cstring) ---
		___tracy_emit_memory_alloc :: proc(ptr: rawptr, size: u64, secure: b32) ---
		___tracy_emit_memory_free :: proc(ptr: rawptr, secure: b32) ---
	}

	// _sl converts an Odin string to a (cstring, length) pair for the C API.
	// raw_data, cstring, and len are all built-in — no import needed.
	_sl :: #force_inline proc(s: string) -> (cstring, u64) {
		return cstring(raw_data(s)), u64(len(s))
	}

	_begin :: #force_inline proc(name: string, loc := #caller_location) -> Zone_Handle {
		id := ___tracy_alloc_srcloc(u32(loc.line), _sl(loc.file_path), _sl(loc.procedure))
		ctx := ___tracy_emit_zone_begin_alloc(id, true)
		___tracy_emit_zone_name(ctx, _sl(name))
		return {id = ctx.id}
	}

	_end :: #force_inline proc(ctx: Zone_Handle) {
		___tracy_emit_zone_end({id = ctx.id, active = true})
	}

	_zone_text :: #force_inline proc(ctx: Zone_Handle, text: string) {
		___tracy_emit_zone_text({id = ctx.id, active = true}, _sl(text))
	}

	_zone_name :: #force_inline proc(ctx: Zone_Handle, name: string) {
		___tracy_emit_zone_name({id = ctx.id, active = true}, _sl(name))
	}

	_zone_value :: #force_inline proc(ctx: Zone_Handle, value: u64) {
		___tracy_emit_zone_value({id = ctx.id, active = true}, value)
	}

	_plot_int :: #force_inline proc(name: string, value: i64) {
		name_c, _ := _sl(name)
		___tracy_emit_plot_int(name_c, value)
	}

	_frame_mark :: #force_inline proc() {
		___tracy_emit_frame_mark(nil)
	}

	// Profiled allocator implementation: wraps the backing allocator and
	// emits Tracy memory alloc/free events for each operation.
	_alloc_proc :: proc(
		allocator_data: rawptr,
		mode: runtime.Allocator_Mode,
		size, alignment: int,
		old_memory: rawptr,
		old_size: int,
		loc := #caller_location,
	) -> (
		[]byte,
		runtime.Allocator_Error,
	) {
		self := cast(^Profiled_Allocator_Data)allocator_data
		new_memory, err := self.backing.procedure(
			self.backing.data,
			mode,
			size,
			alignment,
			old_memory,
			old_size,
			loc,
		)
		if err == .None {
			#partial switch mode {
			case .Alloc, .Alloc_Non_Zeroed:
				if len(new_memory) > 0 {
					___tracy_emit_memory_alloc(raw_data(new_memory), u64(size), false)
				}
			case .Free:
				if old_memory != nil {
					___tracy_emit_memory_free(old_memory, false)
				}
			case .Resize, .Resize_Non_Zeroed:
				if old_memory != nil {
					___tracy_emit_memory_free(old_memory, false)
				}
				if len(new_memory) > 0 {
					___tracy_emit_memory_alloc(raw_data(new_memory), u64(size), false)
				}
			case:
			}
		}
		return new_memory, err
	}
}
