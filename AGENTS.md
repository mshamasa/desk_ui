## How we work together
- Be concise. I will ask for more.
- Use ASD-STE100 style: short sentences, active voice, one instruction per sentence.
  Technical terms are OK.
- Before you change code, show the plan as a tree or a table. Wait for my OK.
  - Docs fixes (typos, wording, comments, `.md` files) need no plan. Do them.

## Plan
- At the start of a session, read `PLAN.md`. The first box that is not checked is where we are.
- When a step is committed, check its box in the same commit.
- If the plan changes, update `PLAN.md` first.

## Code style
- Write each function as a named step. The name tells what you get back, or what the
  step does. Example: `parseArgs` gives a `Config`. You know what it does without reading it.
- A long function must read as a list of named steps. If a block needs a comment to say
  what it does, move it into a function with that name.
  - Example: `main` must show the steps of the program, not the details of each step.
- Give each step a return value. Do not change state that the caller cannot see.
- If a step owns resources, return a struct with `deinit`. The caller does
  `defer x.deinit()`.
- Each step logs its own error. The caller only decides what to do next.
- Order in a file:
  1. imports and constants
  2. types, in the order the entry point uses them
  3. the entry point (`main`)
  4. functions, in the order they are first called

## Documenting calls
- Put call trees in a `.md` file next to the source: `main.zig` → `main.md`.
- Write one tree for each entry point (`main`, a thread, a frame loop). The tree shows the
  calls in order and what each one returns. Use names only, not logic.
- If you change `X.zig`, update `X.md` in the same commit.
- The trees are for me, to read when I debug or change the code.
- Code comments say why. The `.md` tree says how the calls go.
- Use the same tree when you explain a call in chat.

```
main
├─ parseArgs(args)            → Config
├─ instance.socketPath(env)   → path
└─ App.run(...)               → exit code
```

## Project facts
- Linux only, but any distro. Wi-Fi: NetworkManager only. We do not write iwd or
  wpa_supplicant backends. Contributions for them are welcome.
  Use Linux APIs directly.
- Zig 0.17 is on PATH in this directory: direnv (`.envrc`) loads `shell.nix`.
- `zig build test` runs all tests. `zig build shots` saves each dropdown state as a PNG
  in `zig-out/shots`.
- Do UI checks in a headless sway, not on my screen.
- Never join a real network in a test. My Wi-Fi is live.
