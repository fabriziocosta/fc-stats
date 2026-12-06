# FC Stats

**FC Stats** is an Omarchy bar plugin for watching system activity over the current shell session. Click its five-bar CPU indicator to open the history panel.

## What it records

FC Stats takes a snapshot every second and puts available metrics in the panel in this order:

1. CPU usage
2. Memory usage
3. Swap usage
4. One-minute load average
5. GPU utilization
6. GPU memory usage
7. Disk read rate
8. Disk write rate
9. Network receive rate
10. Network send rate
11. Highest available temperature
12. Highest available fan speed
13. Battery power

Hardware-dependent rows appear when the system exposes readings. GPU telemetry uses Linux DRM sysfs counters and `nvidia-smi` when available. Temperature and fan readings come from hwmon and thermal sysfs files. Disk, network, memory, swap, CPU, and load data come from `/proc`.

The history charts use a logarithmic time scale: recent samples have more horizontal detail, while older samples compress toward the left. The CPU indicator summarizes five windows, from left to right: **1 hour, 30 minutes, 10 minutes, 1 minute, and the latest second**.

Charts for percentage metrics use a 0–100 scale. Load is normalized by the logical CPU count for its chart; its readout shows the raw one-minute load average. Throughput, temperature, fan speed, and battery power scale to the largest value in the visible session history. Hover a chart to see its value and wall-clock time.

History stays in memory for the current shell session. To keep longer sessions responsive, FC Stats caps the history at 12,000 points and compacts older points into average buckets that retain their minimum and maximum values. The newest 6,000 points remain at one-second resolution. Restarting the Omarchy shell starts a fresh history.

## Install

Install and enable the plugin with Omarchy:

```sh
omarchy plugin add https://github.com/fabriziocosta/fc-stats.git --enable
```

The widget defaults to the right side of the bar. Click its icon to open the panel. Use the settings gear for chart width and height, and **Reset** to clear the current session history.

## Requirements

- Omarchy shell with shell plugin support
- Linux `/proc` and `/sys` telemetry files
- Python 3
- Optional: `nvidia-smi` for NVIDIA GPU utilization and memory readings

All readings are local and read-only. The collector does not send telemetry anywhere.

## Development

The project source is in `BarWidget.qml` and `collect_stats.py`. The visible plugin version is in `Version.js`; keep it in sync with `manifest.json` and increment a version for every plugin change. This project uses semantic versions: patch releases for fixes, minor releases for new features, and major releases for compatibility changes.

To validate the plugin locally:

```sh
omarchy plugin validate ~/.config/omarchy/plugins/fc-stats
omarchy agent look plugin ~/.config/omarchy/plugins/fc-stats
```

## License

FC Stats is released under the MIT License. See [LICENSE](LICENSE).
