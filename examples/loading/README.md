# Loading

Every wait a page can have, and what Brazier shows for it
([docs/LOADING.md](../../docs/LOADING.md)).

## Features

- "Add one" is safe to send late: while the page is disconnected its clicks
  wait, and are sent in order when the connection is back
- "Delete one" has `attribute.online_only()`: while the page is disconnected
  the browser refuses it
- "Save" has `attribute.disable_while_loading()` and
  `attribute.loading_text("Saving…")`: it cannot be pressed twice, and says
  what it is doing until the server has answered
- The report is an `Async(Report, String)`: the first load shows a status,
  a refresh keeps the last report on the page, and a failure says why
- The links load their page through the server, with `data-brazier-navigating`
  on `<html>` until the page is there
- A bar at the top follows `data-brazier-connection` on `<html>`, in CSS alone

## Run

```bash
cd examples/loading
export SECRET_KEY="$(openssl rand -base64 48)"   # once per shell
gleam run -m brazier/build   # first, and after every change
gleam run
```

Open http://localhost:8080. To see the page without its server, stop the
server (Ctrl-C) and start it again with the same `SECRET_KEY`.

`test_all_cdp.py loading` checks all of it in a browser: it pauses the
server's process, so a click, a navigation and a lost connection really wait.
