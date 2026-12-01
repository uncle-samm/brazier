# Live Dashboard

Auto-refreshing BEAM runtime metrics with sparkline charts, built with
`brazier.application`.

## Features

- Server push with `effect.every` from `init`: no client interaction
  needed. The timer starts on the connected mount; the HTML render drops it
- Real BEAM metrics (process count, memory, uptime), read on the server
  through a small Erlang FFI module (`src/dashboard_ffi.erl`)
- SVG sparklines drawn with `brazier/svg`, over a rolling 30-sample history
- Updates every second
- What the browser owns survives those renders: the "About these numbers"
  `<details>` stays open once opened, and the note field keeps what was
  typed, because the morph leaves alone what the view never rendered

## Run

```bash
cd examples/dashboard
export SECRET_KEY="$(openssl rand -base64 48)"   # once per shell
gleam run -m brazier/build   # first, and after every change
gleam run
```

Open http://localhost:8080 and watch the process count, memory and uptime
update.
