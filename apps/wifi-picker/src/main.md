# main.zig

`wifi-picker`: the Wi-Fi dropdown on a Wayland layer, below the bar.

## main

```
main                                          → exit code
├─ parseArgs(args)                            → Config
│  └─ printUsage(err)                         → 0 for --help, else 2
├─ instance.socketPath(environ)               → path
├─ claimInstance(io, path, command)           → ?Server     null: exit 0
│  ├─ instance.send(io, path, command)        → bool        a running picker took it
│  └─ instance.listen(io, path)               → Server      this run becomes the picker
├─ ui.style.apply(Palette.load(...))                        errors show in the terminal
├─ goToBackground(environ)                                  unless --foreground
│  ├─ instance.logPath(environ)               → path
│  └─ instance.detach(log_path)               → parent | child   the parent exits
├─ wifiIo(gpa, arena, environ)                → Io.Threaded  copy of environ, before SDL
├─ Screen.open(io)                            → Screen
│  ├─ SDLBackend.initSDL()
│  ├─ createWindow()                          → SDL_Window
│  ├─ createRenderer(window)                  → SDL_Renderer
│  └─ createLayer(window)                     → layershell.Surface
├─ dvui.Window.init(...)                      → dvui.Window
├─ wifi.startScan(false)
├─ inbox.startListening(io, server)                         thread: Inbox.listen
├─ app.run(inbox, win, backend, running)                    the loop, below
└─ wifi.cancelScan()                                        then exit 0
```

## App.run (the loop)

```
App.run                                       returns: quit, SDL quit, or closed with no join
├─ inbox.take()                               → ?Command
│  └─ applyCommand(cmd)                       → false on quit
│     ├─ open()                                             layer.show, startScan
│     └─ close()                                            starts the close animation
├─ not shown:
│  ├─ joining()                               → bool        false: return
│  └─ sleepUntilEvent()                       → bool        false: SDL quit
├─ layerChanges()                             → bool        false: compositor took the layer down
│  └─ fitWindow()
└─ drawAndWait(win, backend, interrupted)     → interrupted
   ├─ frame()                                 → up
   │  ├─ picker.dropdown(...)                 → up
   │  └─ picker.apply(actions, wifi)
   └─ hide()                                                when not up
```

## Inbox.listen (thread)

```
Inbox.listen                                  runs until the process ends
├─ instance.accept(io, server)                → ?Command
├─ put(cmd)
└─ dvui.refresh(win)                                        wakes the loop
```
