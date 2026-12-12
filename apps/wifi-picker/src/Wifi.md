# Wifi.zig

The picker's Wi-Fi state, and the scan and join that run in the background. Other files only
start work and read the fields under `lock`. Work that blocks runs off the UI thread.

## Who calls what

```
main.zig     startScan, cancelScan, lock/unlock
preview.zig  startScan
window.zig   lock/unlock
picker.zig   startScan, startJoin      (through picker.apply)
```

## startScan(rescan)

```
startScan(rescan)                                    UI thread, without the lock
├─ lock()
├─ scanning?                                         yes: if rescan, set rescan_queued; return
├─ scan_task.await(io)                               collect the last, finished task
├─ io.concurrent(scanJob, rescan)            → Future     a task of io, so it can be canceled
└─ unlock()
```

## scanJob(first_rescan) — task of io

```
scanJob(first_rescan)                                loops while a rescan is queued
├─ netwifi.scan(gpa, io, rescan)             → ScanResult | error
│  └─ error.Canceled                                 clear scanning, rescan_queued; return
├─ lock()
│  ├─ old scan.deinit(), store the new scan          or store scan_error
│  └─ take rescan_queued                     → again
├─ unlock()
├─ dvui.refresh(win)                                 wakes the UI
└─ again?                                            yes: loop with rescan = true
```

## cancelScan()

```
cancelScan()                                         UI thread, without the lock
├─ lock()
│  ├─ clear rescan_queued
│  └─ take scan_task                         → task  none: return
├─ unlock()
└─ task.cancel(io)                                   kills nmcli; the task locks on its way out
```

## startJoin(req)

```
startJoin(req)                                       UI thread, without the lock
├─ lock()
├─ joining?                                          yes: return (one join at a time)
├─ gpa.dupe(password)                                the caller may wipe its own copy
├─ set joining = req.ssid
├─ std.Thread.spawn(joinJob, req)                    a thread, not a task: never canceled
│  └─ on error: clear joining, wipe(password)
└─ unlock()
```

## joinJob(req) — thread

```
joinJob(req)
├─ netwifi.connect(gpa, io, req)             → ConnectResult
├─ lock()
│  └─ clear joining, attempts += 1, set last = Attempt
├─ unlock()
├─ startScan(false)                                  the active and saved networks changed
├─ dvui.refresh(win)                                 wakes the UI
└─ wipe(password)                                    defer: zero it, then free it
```
