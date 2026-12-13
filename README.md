# applecore

A native task manager for Apple Silicon Macs running macOS 26 or later. Inspect processes, track resource use, and view hardware details. No third-party dependencies.

| Processes | Performance |
| --- | --- |
| ![Processes in dark mode](docs/Processes.png) | ![CPU history in light mode](docs/Performance.png) |

Screenshots use sample data.

### Build

With the Swift 6.2+ command-line tools installed, run

```sh
./build.sh
open .build/applecore.app
```

Run tests with `./test.sh`. Use ⌘1, ⌘2, and ⌘3 to switch views, ⌘F to search, and ⌘P to pause. Enable per-process network tracking in the toolbar menu. A dash means the reading is unavailable.
