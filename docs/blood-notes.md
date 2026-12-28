# Contributor notes for Blood 0.0.23

These notes describe the compiler and runtime behavior encountered while building BloodVM with the version pinned in [workspace.blood](../workspace.blood). Recheck them when upgrading Blood.

## Compiler setup and calls

- If you set `BLOOD_CACHE_DIR`, choose a directory outside the checkout. The compiler rejects a cache inside the project.
- Put positional arguments before labelled arguments.
- Keep calls to private methods in the file that defines them. Dot syntax cannot call a private method from another file, even within the same namespace.

## State and error handling

- Payloads bound by `match` or `is` are immutable. If a struct needs frequent updates, keep its mutable fields outside the enum payload.
- When a generic function returns the payload of a `Result` argument, accept `move r` and match on `move r`.
- A closure with an open failure row cannot have its failures caught directly. Return a `Result` from the closure instead.
- When handling several error types, name each type in its own `catch` arm. A generic `catch { e => ... }` arm can only ignore or rethrow the error.

## Layers and threads

Each `let` step in a layer needs an explicit type and a single call to a plain function.

A dedicated thread cannot access a layer whose parameters or state live on another thread’s stack. Pass plain values into the thread and `provide` the layers in a helper it calls. See `cpu_thread` in [bloodvm/cpus.blood](../bloodvm/cpus.blood).

Threads default to an 8 MiB stack. Set `std.sys.Thread.Options { stack_bytes }` to override it. Linux may allocate a 2 MiB huge page for a stack, which can affect [memory measurements](benchmarks.md#memory).

## Calling C

- Blood passes slices as a pointer and a length. Use `@ptr` when the C function expects only a pointer.
- Take the address of a `@c_fn` to keep it in the executable. A call through an `extern service` alone is insufficient. See `link_helpers` in [host/ram.blood](../host/ram.blood).

## JSON decoding

Use `@std.Json(rename: "x")` to map a field to a JSON key and `@std.Json(deny_unknown_fields)` to reject unexpected keys. A field can be omitted if it has a default value or an `Option` type.
