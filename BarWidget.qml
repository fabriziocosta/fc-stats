pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui as Ui
import "Version.js" as Version

Ui.BarWidget {
  id: root
  moduleName: "fc-stats"
  implicitWidth: Style.space(24)
  implicitHeight: button.implicitHeight

  property bool panelOpen: false
  property bool settingsOpen: false
  property var samples: []
  property var previousCpu: null
  property real cpuPercent: 0
  property real memoryPercent: 0
  property real loadOne: 0
  property real swapPercent: 0
  property real gpuPercent: 0
  property real gpuMemoryPercent: 0
  property real diskReadRate: 0
  property real diskWriteRate: 0
  property real networkReceiveRate: 0
  property real networkSendRate: 0
  property real temperatureC: 0
  property real fanRpm: 0
  property real batteryWatts: 0
  property string batteryState: ""
  property int cpuCount: 1
  property var previousSnapshot: null
  property var metricAvailability: ({})
  property real lastElapsedMs: -1
  property real sessionStartElapsed: -1
  property string hoveredSeries: ""
  property int hoveredSampleIndex: -1
  property bool hoveredIsPeak: false
  property bool controlHeld: false
  property var cursorGraph: null
  property real cursorX: 0
  property bool cursorInsideGraph: false
  onPanelOpenChanged: if (!panelOpen) updateControlState(false)
  readonly property int maxHistorySamples: 12000
  readonly property int maxChartWidth: 1200
  readonly property int maxChartHeight: 240
  readonly property int chartWidth: {
    var width = parseInt(String(setting("chartWidth", 300)), 10)
    if (!isFinite(width)) width = 300
    return Math.max(160, Math.min(maxChartWidth, width))
  }
  readonly property int chartHeight: {
    var height = parseInt(String(setting("chartHeight", 48)), 10)
    if (!isFinite(height)) height = 48
    return Math.max(30, Math.min(maxChartHeight, height))
  }
  readonly property var cpuBarWindows: [3600000, 1800000, 600000, 60000, 0]
  readonly property var metricFields: ["cpu", "memory", "swap", "load", "loadNormalized", "gpu",
                                      "gpuMemory", "diskRead", "diskWrite", "networkReceive",
                                      "networkSend", "temperature", "fan", "battery"]
  readonly property string collectorPath: {
    var dir = String(Qt.resolvedUrl("."))
    if (dir.indexOf("file://") === 0) dir = dir.substring(7)
    return dir.replace(/\/$/, "") + "/collect_stats.py"
  }
  readonly property var chartMetrics: {
    var rows = ["cpu", "memory", "swap", "load"]
    if (metricAvailability.gpu) rows.push("gpu")
    if (metricAvailability.gpuMemory) rows.push("gpuMemory")
    if (metricAvailability.diskRead) rows.push("diskRead")
    if (metricAvailability.diskWrite) rows.push("diskWrite")
    if (metricAvailability.networkReceive) rows.push("networkReceive")
    if (metricAvailability.networkSend) rows.push("networkSend")
    if (metricAvailability.temperature) rows.push("temperature")
    if (metricAvailability.fan) rows.push("fan")
    if (metricAvailability.battery) rows.push("battery")
    return rows
  }
  readonly property real controlWidth: Style.space(80)
  readonly property real controlLabelWidth: Style.space(14)
  readonly property real controlGap: Style.space(8)
  readonly property real controlHeight: Style.spacing.controlHeight
  readonly property real controlUnitWidth: controlLabelWidth + controlGap + controlWidth
  readonly property real controlGroupWidth: controlUnitWidth * 3 + controlGap * 2

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string hoverReadout: {
    var index = hoveredSampleIndex
    var series = hoveredSeries
    if (!series || index < 0 || index >= samples.length) return ""
    var sample = samples[index]
    var label = metricLabel(series)
    var timestamp = hoveredIsPeak && isFinite(Number(sample[series + "MaxTime"]))
      ? Number(sample[series + "MaxTime"]) : sample.time
    var value = hoveredIsPeak ? sample[series + "Max"] : sample[series]
    return strings.t("hover.details")
      .arg(formatSampleTime(timestamp))
      .arg(label)
      .arg(metricDisplayValue(series, value, sample))
  }

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function updateSetting(name, value) {
    var entry = { id: root.moduleName }
    for (var key in root.settings) if (key !== "id") entry[key] = root.settings[key]
    entry[name] = value
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function metricLabel(series) { return strings.t("metric." + series) }

  function metricColor(series) {
    if (["cpu", "gpu", "networkReceive", "fan"].indexOf(series) !== -1)
      return Commons.Color.accent
    if (["memory", "gpuMemory", "diskRead"].indexOf(series) !== -1)
      return Qt.darker(Commons.Color.accent, 1.55)
    if (["load", "swap", "diskWrite", "temperature"].indexOf(series) !== -1)
      return Commons.Color.urgent
    if (["networkSend", "battery"].indexOf(series) !== -1) return Commons.Color.popups.text
    return Commons.Color.accent
  }

  function metricDisplay(series, data) {
    return metricDisplayValue(series, data ? data[series] : null, data)
  }

  function metricDisplayValue(series, rawValue, data) {
    if (rawValue === null || rawValue === undefined || !isFinite(Number(rawValue)))
      return "—"
    var value = Number(rawValue)
    if (["cpu", "memory", "swap", "gpu", "gpuMemory"].indexOf(series) !== -1)
      return Commons.I18n.formatNumber(value, 1) + "%"
    if (series === "load") return Commons.I18n.formatNumber(value, 2)
    if (["diskRead", "diskWrite", "networkReceive", "networkSend"].indexOf(series) !== -1)
      return formatRate(value)
    if (series === "temperature") return Commons.I18n.formatNumber(value, 1) + " °C"
    if (series === "fan") return Commons.I18n.formatNumber(Math.round(value)) + " RPM"
    if (series === "battery") return (data.batteryState ? data.batteryState + " · " : "")
      + Commons.I18n.formatNumber(value, 1) + " W"
    return Commons.I18n.formatNumber(value, 1)
  }

  function formatRate(bytesPerSecond) {
    var value = Math.max(0, Number(bytesPerSecond))
    var unit = "B/s"
    if (value >= 1024 * 1024 * 1024) { value /= 1024 * 1024 * 1024; unit = "GiB/s" }
    else if (value >= 1024 * 1024) { value /= 1024 * 1024; unit = "MiB/s" }
    else if (value >= 1024) { value /= 1024; unit = "KiB/s" }
    return Commons.I18n.formatNumber(value, value < 10 ? 1 : 0) + " " + unit
  }

  function graphValue(series, data) {
    if (!data || data[series] === null || data[series] === undefined) return 0
    return series === "load" ? Number(data.loadNormalized) : Number(data[series])
  }

  function graphRangeValue(series, data, edge) {
    var field = series === "load" ? "loadNormalized" : series
    var value = data[field + edge]
    return value === null || value === undefined ? graphValue(series, data) : Number(value)
  }

  function seriesScaleMax(series, data) {
    if (["cpu", "memory", "swap", "gpu", "gpuMemory", "load"].indexOf(series) !== -1) return 100
    var maximum = 0
    for (var i = 0; i < data.length; i++)
      maximum = Math.max(maximum, graphRangeValue(series, data[i], "Max"))
    return maximum > 0 ? maximum : 1
  }

  function graphPercent(series, data, scaleMax) {
    return Math.max(0, Math.min(100, 100 * graphValue(series, data) / scaleMax))
  }

  function graphRangePercent(series, data, edge, scaleMax) {
    return Math.max(0, Math.min(100, 100 * graphRangeValue(series, data, edge) / scaleMax))
  }

  function moduleWidgets() {
    if (root.bar && typeof root.bar.moduleWidgets === "function") {
      var widgets = root.bar.moduleWidgets(root.moduleName)
      if (widgets && widgets.length > 0) return widgets
    }
    return [root]
  }

  function syncFromOwner() {
    var widgets = moduleWidgets()
    var owner = widgets.length > 0 ? widgets[0] : null
    if (!owner || owner === root) return
    samples = owner.samples
    previousCpu = owner.previousCpu
    cpuPercent = owner.cpuPercent
    memoryPercent = owner.memoryPercent
    loadOne = owner.loadOne
    swapPercent = owner.swapPercent
    gpuPercent = owner.gpuPercent
    gpuMemoryPercent = owner.gpuMemoryPercent
    diskReadRate = owner.diskReadRate
    diskWriteRate = owner.diskWriteRate
    networkReceiveRate = owner.networkReceiveRate
    networkSendRate = owner.networkSendRate
    temperatureC = owner.temperatureC
    fanRpm = owner.fanRpm
    batteryWatts = owner.batteryWatts
    batteryState = owner.batteryState
    cpuCount = owner.cpuCount
    previousSnapshot = owner.previousSnapshot
    metricAvailability = owner.metricAvailability
    lastElapsedMs = owner.lastElapsedMs
    sessionStartElapsed = owner.sessionStartElapsed
  }

  function mergeSamples(a, b) {
    var aCount = a.sampleCount || 1
    var bCount = b.sampleCount || 1
    var count = aCount + bCount
    var aCpuWeight = Math.max(0, Number(a.cpuWeightMs) || 0)
    var bCpuWeight = Math.max(0, Number(b.cpuWeightMs) || 0)
    var cpuWeight = aCpuWeight + bCpuWeight
    var mean = function(left, right) { return (left * aCount + right * bCount) / count }
    var cpuMean = cpuWeight > 0
      ? (a.cpu * aCpuWeight + b.cpu * bCpuWeight) / cpuWeight
      : mean(a.cpu, b.cpu)
    var aElapsed = Number(a.elapsed)
    var bElapsed = Number(b.elapsed)
    var aTime = Number(a.time)
    var bTime = Number(b.time)
    var merged = {
      time: (aTime * aCount + bTime * bCount) / count,
      elapsed: (aElapsed * aCount + bElapsed * bCount) / count,
      startTime: a.startTime === undefined ? a.time : a.startTime,
      endTime: b.endTime === undefined ? b.time : b.endTime,
      startElapsed: a.startElapsed === undefined ? a.elapsed : a.startElapsed,
      endElapsed: b.endElapsed === undefined ? b.elapsed : b.endElapsed,
      sampleCount: count, cpuWeightMs: cpuWeight,
                   batteryState: a.batteryState || b.batteryState }
    for (var i = 0; i < metricFields.length; i++) {
      var field = metricFields[i]
      var left = a[field]
      var right = b[field]
      var leftValid = typeof left === "number" && isFinite(left)
      var rightValid = typeof right === "number" && isFinite(right)
      if (field === "cpu") merged[field] = cpuMean
      else if (leftValid && rightValid) merged[field] = mean(left, right)
      else merged[field] = leftValid ? left : (rightValid ? right : null)
      var leftMin = leftValid ? (a[field + "Min"] === undefined ? left : a[field + "Min"]) : null
      var rightMin = rightValid ? (b[field + "Min"] === undefined ? right : b[field + "Min"]) : null
      var leftMax = leftValid ? (a[field + "Max"] === undefined ? left : a[field + "Max"]) : null
      var rightMax = rightValid ? (b[field + "Max"] === undefined ? right : b[field + "Max"]) : null
      var leftMinValid = typeof leftMin === "number" && isFinite(leftMin)
      var rightMinValid = typeof rightMin === "number" && isFinite(rightMin)
      var leftMaxValid = typeof leftMax === "number" && isFinite(leftMax)
      var rightMaxValid = typeof rightMax === "number" && isFinite(rightMax)
      var takeLeftMin = leftMinValid && (!rightMinValid || leftMin <= rightMin)
      var takeLeftMax = leftMaxValid && (!rightMaxValid || leftMax >= rightMax)
      merged[field + "Min"] = takeLeftMin ? leftMin : (rightMinValid ? rightMin : null)
      merged[field + "Max"] = takeLeftMax ? leftMax : (rightMaxValid ? rightMax : null)
      merged[field + "MinTime"] = takeLeftMin
        ? (a[field + "MinTime"] === undefined ? a.time : a[field + "MinTime"])
        : (rightMinValid ? (b[field + "MinTime"] === undefined ? b.time : b[field + "MinTime"]) : null)
      merged[field + "MaxTime"] = takeLeftMax
        ? (a[field + "MaxTime"] === undefined ? a.time : a[field + "MaxTime"])
        : (rightMaxValid ? (b[field + "MaxTime"] === undefined ? b.time : b[field + "MaxTime"]) : null)
      merged[field + "MinElapsed"] = takeLeftMin
        ? (a[field + "MinElapsed"] === undefined ? a.elapsed : a[field + "MinElapsed"])
        : (rightMinValid ? (b[field + "MinElapsed"] === undefined ? b.elapsed : b[field + "MinElapsed"]) : null)
      merged[field + "MaxElapsed"] = takeLeftMax
        ? (a[field + "MaxElapsed"] === undefined ? a.elapsed : a[field + "MaxElapsed"])
        : (rightMaxValid ? (b[field + "MaxElapsed"] === undefined ? b.elapsed : b[field + "MaxElapsed"]) : null)
    }
    return merged
  }

  function compactHistory(history) {
    if (history.length < maxHistorySamples) return history
    // Keep the newest half at one-second resolution. Pairwise averages and
    // ranges compact older data without erasing session-wide trends or spikes.
    var olderCount = Math.floor(history.length / 2)
    if (olderCount % 2 !== 0) olderCount--
    var compacted = []
    for (var i = 0; i < olderCount; i += 2)
      compacted.push(mergeSamples(history[i], history[i + 1]))
    for (var j = olderCount; j < history.length; j++) compacted.push(history[j])
    return compacted
  }

  function sample() {
    var widgets = moduleWidgets()
    if (widgets.length > 0 && widgets[0] !== root) {
      syncFromOwner()
      return
    }
    if (statsProcess.running) return
    statsWatchdog.restart()
    statsProcess.running = true
  }

  function sampleRate(key, snapshot, intervalMs) {
    if (!snapshot || typeof snapshot[key] !== "number" || !isFinite(snapshot[key])
        || !previousSnapshot || typeof previousSnapshot[key] !== "number"
        || !isFinite(previousSnapshot[key]) || intervalMs <= 0
        || snapshot[key] < previousSnapshot[key]) return 0
    return (snapshot[key] - previousSnapshot[key]) * 1000 / intervalMs
  }

  function applySnapshot(raw) {
    var text = String(raw || "").trim()
    if (text.length === 0 || text.length > 16384) return
    var snapshot
    try { snapshot = JSON.parse(text) } catch (error) { return }
    if (!snapshot || typeof snapshot !== "object") return
    var elapsed = Number(snapshot.elapsed_ms)
    var wallTime = Number(snapshot.time_ms)
    if (!isFinite(elapsed) || elapsed < 0 || !isFinite(wallTime)) return
    if (lastElapsedMs >= 0 && elapsed <= lastElapsedMs) elapsed = lastElapsedMs + 1
    var intervalMs = lastElapsedMs >= 0 ? elapsed - lastElapsedMs : 0

    var cpuTotal = Number(snapshot.cpu_total)
    var cpuIdle = Number(snapshot.cpu_idle)
    if (isFinite(cpuTotal) && isFinite(cpuIdle)) {
      var cpu = { total: cpuTotal, idle: cpuIdle }
      if (previousCpu) {
        var totalDelta = cpu.total - previousCpu.total
        var idleDelta = cpu.idle - previousCpu.idle
        if (totalDelta > 0)
          cpuPercent = Math.max(0, Math.min(100, 100 * (totalDelta - idleDelta) / totalDelta))
      }
      previousCpu = cpu
    }
    var cores = Number(snapshot.cpu_cores)
    if (isFinite(cores) && cores > 0) cpuCount = Math.floor(cores)

    var readNumber = function(value) {
      return typeof value === "number" && isFinite(value) ? value : null
    }
    var memory = readNumber(snapshot.memory)
    var swap = readNumber(snapshot.swap)
    var load = readNumber(snapshot.load)
    if (memory !== null) memoryPercent = Math.max(0, Math.min(100, memory))
    if (swap !== null) swapPercent = Math.max(0, Math.min(100, swap))
    if (load !== null) loadOne = Math.max(0, load)
    gpuPercent = readNumber(snapshot.gpu) === null ? gpuPercent : Math.max(0, Math.min(100, snapshot.gpu))
    gpuMemoryPercent = readNumber(snapshot.gpu_memory) === null
      ? gpuMemoryPercent : Math.max(0, Math.min(100, snapshot.gpu_memory))
    diskReadRate = sampleRate("disk_read_bytes", snapshot, intervalMs)
    diskWriteRate = sampleRate("disk_write_bytes", snapshot, intervalMs)
    networkReceiveRate = sampleRate("network_receive_bytes", snapshot, intervalMs)
    networkSendRate = sampleRate("network_send_bytes", snapshot, intervalMs)
    temperatureC = readNumber(snapshot.temperature_c) === null ? temperatureC : snapshot.temperature_c
    fanRpm = readNumber(snapshot.fan_rpm) === null ? fanRpm : snapshot.fan_rpm
    batteryWatts = readNumber(snapshot.battery_watts) === null ? batteryWatts : snapshot.battery_watts
    batteryState = typeof snapshot.battery_state === "string" ? snapshot.battery_state : ""

    metricAvailability = {
      swap: swap !== null,
      gpu: readNumber(snapshot.gpu) !== null,
      gpuMemory: readNumber(snapshot.gpu_memory) !== null,
      diskRead: readNumber(snapshot.disk_read_bytes) !== null,
      diskWrite: readNumber(snapshot.disk_write_bytes) !== null,
      networkReceive: readNumber(snapshot.network_receive_bytes) !== null,
      networkSend: readNumber(snapshot.network_send_bytes) !== null,
      temperature: readNumber(snapshot.temperature_c) !== null,
      fan: readNumber(snapshot.fan_rpm) !== null,
      battery: readNumber(snapshot.battery_watts) !== null
    }

    if (sessionStartElapsed < 0) sessionStartElapsed = elapsed
    var values = {
      cpu: cpuPercent,
      memory: memoryPercent,
      swap: metricAvailability.swap ? swapPercent : null,
      load: loadOne,
      loadNormalized: Math.max(0, Math.min(100, 100 * loadOne / Math.max(1, cpuCount))),
      gpu: metricAvailability.gpu ? gpuPercent : null,
      gpuMemory: metricAvailability.gpuMemory ? gpuMemoryPercent : null,
      diskRead: metricAvailability.diskRead ? diskReadRate : null,
      diskWrite: metricAvailability.diskWrite ? diskWriteRate : null,
      networkReceive: metricAvailability.networkReceive ? networkReceiveRate : null,
      networkSend: metricAvailability.networkSend ? networkSendRate : null,
      temperature: metricAvailability.temperature ? temperatureC : null,
      fan: metricAvailability.fan ? fanRpm : null,
      battery: metricAvailability.battery ? batteryWatts : null
    }
    var sample = { time: wallTime, elapsed: elapsed, startTime: wallTime, endTime: wallTime,
                   startElapsed: elapsed, endElapsed: elapsed, sampleCount: 1,
                   cpuWeightMs: intervalMs, batteryState: batteryState }
    for (var i = 0; i < metricFields.length; i++) {
      var field = metricFields[i]
      sample[field] = values[field]
      sample[field + "Min"] = values[field]
      sample[field + "Max"] = values[field]
      sample[field + "MinTime"] = wallTime
      sample[field + "MaxTime"] = wallTime
      sample[field + "MinElapsed"] = elapsed
      sample[field + "MaxElapsed"] = elapsed
    }
    var history = samples.slice(0)
    history.push(sample)
    samples = compactHistory(history)
    previousSnapshot = snapshot
    lastElapsedMs = elapsed
    root.broadcast("syncFromOwner")
  }

  function cpuBarLevel(index) {
    if (index === 4) return cpuPercent
    if (samples.length === 0) return cpuPercent
    var cutoff = samples[samples.length - 1].elapsed - cpuBarWindows[index]
    var weightedTotal = 0
    var totalWeight = 0
    for (var i = samples.length - 1; i >= 0; i--) {
      var sample = samples[i]
      if (sample.elapsed < cutoff) break
      var weight = Math.max(0, Number(sample.cpuWeightMs) || 0)
      weightedTotal += sample.cpu * weight
      totalWeight += weight
    }
    return totalWeight > 0 ? weightedTotal / totalWeight : cpuPercent
  }

  function cpuBarColor(level) {
    return Qt.hsla(Commons.Color.accent.hslHue,
                   Commons.Color.accent.hslSaturation * Math.max(0, Math.min(1, level / 100)),
                   Commons.Color.accent.hslLightness,
                   Commons.Color.accent.a)
  }

  function formatSampleTime(timestamp) {
    return new Date(timestamp).toLocaleString(Qt.locale(Commons.I18n.formatLocale), "yyyy-MM-dd HH:mm:ss")
  }

  function updateControlState(held) {
    if (controlHeld === held) return
    controlHeld = held
    if (held) {
      if (cursorInsideGraph && cursorGraph) {
        hoveredSeries = cursorGraph.series
        hoveredSampleIndex = cursorGraph.peakWithinPixels(cursorX, 20)
        hoveredIsPeak = hoveredSampleIndex >= 0
      }
    } else if (cursorInsideGraph && cursorGraph) {
      hoveredSeries = cursorGraph.series
      hoveredSampleIndex = cursorGraph.sampleIndexAt(cursorX)
      hoveredIsPeak = false
    } else {
      hoveredSeries = ""
      hoveredSampleIndex = -1
      hoveredIsPeak = false
    }
  }

  function resetHistory() {
    root.broadcast("clearHistoryLocal")
    root.broadcast("sample")
  }

  function clearHistoryLocal() {
    samples = []
    previousCpu = null
    previousSnapshot = null
    cpuPercent = 0
    memoryPercent = 0
    loadOne = 0
    swapPercent = 0
    gpuPercent = 0
    gpuMemoryPercent = 0
    diskReadRate = 0
    diskWriteRate = 0
    networkReceiveRate = 0
    networkSendRate = 0
    temperatureC = 0
    fanRpm = 0
    batteryWatts = 0
    batteryState = ""
    metricAvailability = ({})
    lastElapsedMs = -1
    sessionStartElapsed = -1
  }

  Ui.WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    hasVisualContent: true
    tooltipText: strings.t("tooltip")
    active: false
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.LeftButton) root.panelOpen = !root.panelOpen
    }
  }

  Row {
    anchors.centerIn: button
    spacing: Style.space(2)
    height: Style.space(18)
    Repeater {
      model: 5
      delegate: Item {
        required property int index
        width: Style.space(3)
        height: Style.space(18)
        Rectangle {
          anchors.fill: parent
          radius: Style.space(2)
          color: Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g,
                         Commons.Color.muted.b, 0.35)
        }
        Rectangle {
          width: parent.width
          height: parent.height * Math.max(0, Math.min(100, root.cpuBarLevel(index))) / 100
          anchors.bottom: parent.bottom
          radius: Style.space(2)
          color: root.cpuBarColor(root.cpuBarLevel(index))
        }
      }
    }
  }

  Process {
    id: statsProcess
    command: ["python3", root.collectorPath]
    stdout: StdioCollector {
      waitForEnd: false
      onStreamFinished: root.applySnapshot(text)
    }
    stderr: StdioCollector { waitForEnd: false }
    onExited: statsWatchdog.stop()
  }

  Timer {
    id: statsWatchdog
    interval: 1500
    repeat: false
    onTriggered: if (statsProcess.running) statsProcess.running = false
  }

  Component.onCompleted: {
    sample()
    sampler.start()
  }

  Timer {
    id: sampler
    interval: 1000
    repeat: true
    running: true
    onTriggered: root.sample()
  }

  Ui.KeyboardPanel {
    id: popup
    anchorItem: button
    bar: root.bar
    owner: root
    open: root.panelOpen
    focusTarget: keyCatcher
    contentWidth: popup.fittedContentWidth(Math.max(root.chartWidth + Style.space(34),
                                                     root.controlGroupWidth + Style.space(24)))
    contentHeight: popup.fittedContentHeight(content.implicitHeight)

    Column {
      id: content
      width: parent.width
      spacing: Style.space(10)

      Item {
        id: keyCatcher
        width: 0
        height: 0
        focus: root.panelOpen
        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          if (event.key === Qt.Key_Control) {
            root.updateControlState(true)
            event.accepted = true
          }
        }
        Keys.onReleased: function(event) {
          if (event.key === Qt.Key_Control) {
            root.updateControlState(false)
            event.accepted = true
          }
        }
        onActiveFocusChanged: if (!activeFocus) root.updateControlState(false)
      }

      Item {
        width: parent.width
        height: Style.spacing.controlHeight
        Text {
          anchors.centerIn: parent
          width: parent.width
          textFormat: Text.PlainText
          text: strings.t("title")
          color: Commons.Color.popups.text
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
          font.bold: true
          horizontalAlignment: Text.AlignHCenter
          elide: Text.ElideNone
        }
        Ui.Button {
          id: settingsButton
          width: Style.spacing.controlHeight
          height: Style.spacing.controlHeight
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          iconText: "󰒓"
          tooltipText: strings.t("settings")
          foreground: Commons.Color.popups.text
          accent: Commons.Color.accent
          onClicked: root.settingsOpen = !root.settingsOpen
        }
      }

      Text {
        width: parent.width
        height: Style.space(34)
        textFormat: Text.PlainText
        text: root.hoverReadout
        color: Commons.Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
      }

      Item {
        width: parent.width
        height: controlsRow.implicitHeight
        visible: root.settingsOpen

        Row {
          id: controlsRow
          anchors.horizontalCenter: parent.horizontalCenter
          width: root.controlGroupWidth
          spacing: root.controlGap

          Item {
            width: root.controlUnitWidth
            height: root.controlHeight
            Text {
              width: root.controlLabelWidth
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: strings.t("historyWidthLabel")
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              horizontalAlignment: Text.AlignHCenter
            }
            Ui.NumberField {
              id: widthField
              x: root.controlLabelWidth + root.controlGap
              width: root.controlWidth
              height: root.controlHeight
              fieldWidth: root.controlWidth
              value: root.chartWidth
              from: 160
              to: root.maxChartWidth
              stepSize: 10
              fontSize: Style.font.caption
              foreground: Commons.Color.popups.text
              accent: Commons.Color.accent
              onModified: function(next) { root.updateSetting("chartWidth", next) }
            }
          }
          Item {
            width: root.controlUnitWidth
            height: root.controlHeight
            Text {
              width: root.controlLabelWidth
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: strings.t("historyHeightLabel")
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              horizontalAlignment: Text.AlignHCenter
            }
            Ui.NumberField {
              id: heightField
              x: root.controlLabelWidth + root.controlGap
              width: root.controlWidth
              height: root.controlHeight
              fieldWidth: root.controlWidth
              value: root.chartHeight
              from: 30
              to: root.maxChartHeight
              stepSize: 2
              fontSize: Style.font.caption
              foreground: Commons.Color.popups.text
              accent: Commons.Color.accent
              onModified: function(next) { root.updateSetting("chartHeight", next) }
            }
          }
          Item {
            width: root.controlUnitWidth
            height: root.controlHeight
            Text {
              width: root.controlLabelWidth
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: "󰑐"
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.subtitle
              horizontalAlignment: Text.AlignHCenter
            }
            Ui.Button {
              id: resetButton
              x: root.controlLabelWidth + root.controlGap
              width: root.controlWidth
              height: root.controlHeight
              text: strings.t("reset")
              tooltipText: strings.t("resetTooltip")
              bordered: true
              foreground: Commons.Color.popups.text
              accent: Commons.Color.accent
              fontSize: Style.font.caption
              horizontalPadding: Style.space(5)
              verticalPadding: Style.space(2)
              onClicked: root.resetHistory()
            }
          }
        }
      }

      Flickable {
        width: parent.width
        height: Math.min(root.chartMetrics.length * Style.space(root.chartHeight + 18), Style.space(560))
        contentWidth: width
        contentHeight: chartRows.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        Column {
          id: chartRows
          width: parent.width
          spacing: Style.space(8)
          Repeater {
            model: root.chartMetrics
            delegate: Item {
              required property string modelData
              width: chartRows.width
              height: Style.space(root.chartHeight + 18)
              ChartRow {
                anchors.fill: parent
                label: root.metricLabel(parent.modelData)
                value: root.samples.length ? root.metricDisplay(parent.modelData, root.samples[root.samples.length - 1]) : "—"
                trace: root.metricColor(parent.modelData)
                series: parent.modelData
              }
            }
          }
        }
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: "v" + Version.value
        color: Qt.darker(Commons.Color.popups.text, 1.4)
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        horizontalAlignment: Text.AlignHCenter
      }
    }
  }

  component ChartRow: Item {
    id: row
    property string label: ""
    property string value: ""
    property color trace: Commons.Color.accent
    property string series: "cpu"

    function pointX(index, data, currentTime, logDuration) {
      return xAtElapsed(data[index].elapsed, currentTime, logDuration)
    }

    function xAtElapsed(elapsed, currentTime, logDuration) {
      var age = currentTime - elapsed
      return graph.width * (1 - Math.log(1 + age / 1000) / logDuration)
    }

    function sampleIndexAt(x) {
      var data = root.samples
      if (data.length === 0) return -1
      if (data.length === 1) return 0
      var currentTime = data[data.length - 1].elapsed
      var duration = Math.max(1000, currentTime - root.sessionStartElapsed)
      var logDuration = Math.log(1 + duration / 1000)
      var low = 0
      var high = data.length - 1
      while (low < high) {
        var middle = Math.floor((low + high) / 2)
        if (pointX(middle, data, currentTime, logDuration) < x) low = middle + 1
        else high = middle
      }
      if (low > 0) {
        var before = pointX(low - 1, data, currentTime, logDuration)
        var after = pointX(low, data, currentTime, logDuration)
        if (Math.abs(x - before) <= Math.abs(after - x)) return low - 1
      }
      return low
    }

    function peakWithinPixels(x, radius) {
      var data = root.samples
      if (data.length === 0) return -1
      var now = data[data.length - 1].elapsed
      var duration = Math.max(1000, now - root.sessionStartElapsed)
      var logDuration = Math.log(1 + duration / 1000)
      var bestIndex = -1
      var bestValue = -Infinity
      var bestDistance = Infinity
      for (var i = 0; i < data.length; i++) {
        if (data[i][row.series] === null || data[i][row.series] === undefined) continue
        var peakElapsed = Number(data[i][row.series + "MaxElapsed"])
        if (!isFinite(peakElapsed)) peakElapsed = data[i].elapsed
        var px = xAtElapsed(peakElapsed, now, logDuration)
        var distance = Math.abs(px - x)
        if (distance > radius) continue
        var value = root.graphRangeValue(row.series, data[i], "Max")
        if (value > bestValue || (value === bestValue && distance < bestDistance)) {
          bestIndex = i
          bestValue = value
          bestDistance = distance
        }
      }
      return bestIndex >= 0 ? bestIndex : sampleIndexAt(x)
    }

    Text {
      id: metricLabel
      anchors.left: parent.left
      anchors.top: parent.top
      textFormat: Text.PlainText
      text: row.label
      color: Commons.Color.popups.text
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
    }
    Text {
      anchors.right: parent.right
      anchors.top: parent.top
      textFormat: Text.PlainText
      text: row.value
      color: row.trace
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      font.bold: true
    }
    Canvas {
      id: graph
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      height: Style.space(root.chartHeight)
      onPaint: {
        var ctx = getContext("2d")
        ctx.clearRect(0, 0, width, height)
        ctx.fillStyle = Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g, Commons.Color.muted.b, 0.22)
        ctx.fillRect(0, height - 1, width, 1)
        var data = root.samples
        if (data.length < 2) return
        var now = data[data.length - 1].elapsed
        var duration = Math.max(1000, now - root.sessionStartElapsed)
        var logDuration = Math.log(1 + duration / 1000)
        var scaleMax = root.seriesScaleMax(row.series, data)

        // Fill each compact time interval between its minimum and maximum,
        // leaving the average trace visible over the preserved peak envelope.
        for (var envelope = 0; envelope < data.length; envelope++) {
          var bucket = data[envelope]
          if ((bucket.sampleCount || 1) < 2) continue
          var startElapsed = bucket.startElapsed === undefined ? bucket.elapsed : bucket.startElapsed
          var endElapsed = bucket.endElapsed === undefined ? bucket.elapsed : bucket.endElapsed
          var startX = row.xAtElapsed(startElapsed, now, logDuration)
          var endX = row.xAtElapsed(endElapsed, now, logDuration)
          var lowPercent = root.graphRangePercent(row.series, bucket, "Max", scaleMax)
          var highPercent = root.graphRangePercent(row.series, bucket, "Min", scaleMax)
          var lowY = height - 2 - lowPercent * (height - 4) / 100
          var highY = height - 2 - highPercent * (height - 4) / 100
          ctx.fillStyle = Qt.rgba(row.trace.r, row.trace.g, row.trace.b, 0.18)
          ctx.fillRect(Math.min(startX, endX), Math.min(lowY, highY),
                       Math.max(1, Math.abs(endX - startX)), Math.max(1, Math.abs(highY - lowY)))
        }

        ctx.beginPath()
        for (var i = 0; i < data.length; i++) {
          var age = now - data[i].elapsed
          var x = width * (1 - Math.log(1 + age / 1000) / logDuration)
          var value = root.graphPercent(row.series, data[i], scaleMax)
          var y = height - 2 - value * (height - 4) / 100
          if (i === 0) ctx.moveTo(x, y)
          else ctx.lineTo(x, y)
        }
        ctx.strokeStyle = row.trace
        ctx.lineWidth = 1.7
        ctx.lineJoin = "round"
        ctx.lineCap = "round"
        ctx.stroke()
        ctx.lineTo(width, height)
        ctx.lineTo(0, height)
        ctx.closePath()
        ctx.globalAlpha = 0.10
        ctx.fillStyle = row.trace
        ctx.fill()
        ctx.globalAlpha = 1

        // One dot for each second, with a 2 px minute dot and 4 px hour dot.
        // All use the same compressed-time mapping as the plotted samples.
        ctx.beginPath()
        for (var tick = 0; tick < data.length; tick++) {
          var tickAge = now - data[tick].elapsed
          var tickX = width * (1 - Math.log(1 + tickAge / 1000) / logDuration)
          var elapsedSeconds = Math.floor((data[tick].elapsed - root.sessionStartElapsed) / 1000)
          var radius = elapsedSeconds > 0 && elapsedSeconds % 3600 === 0 ? 2
            : elapsedSeconds > 0 && elapsedSeconds % 60 === 0 ? 1 : 0.5
          tickX = Math.max(radius, Math.min(width - radius, tickX))
          ctx.moveTo(tickX + radius, height - 2)
          ctx.arc(tickX, height - 2, radius, 0, Math.PI * 2)
        }
        ctx.fillStyle = Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g,
                                Commons.Color.popups.text.b, 0.50)
        ctx.fill()

        if (root.hoveredSeries === row.series
            && root.hoveredSampleIndex >= 0 && root.hoveredSampleIndex < data.length) {
          var hovered = data[root.hoveredSampleIndex]
          var guideElapsed = root.hoveredIsPeak ? Number(hovered[row.series + "MaxElapsed"]) : hovered.elapsed
          if (!isFinite(guideElapsed)) guideElapsed = hovered.elapsed
          var guideX = row.xAtElapsed(guideElapsed, now, logDuration)
          var plottedPercent = root.hoveredIsPeak
            ? root.graphRangePercent(row.series, hovered, "Max", scaleMax)
            : root.graphPercent(row.series, hovered, scaleMax)
          var guideY = height - 2 - plottedPercent * (height - 4) / 100
          ctx.beginPath()
          ctx.moveTo(guideX, 0)
          ctx.lineTo(guideX, height)
          ctx.strokeStyle = Qt.rgba(row.trace.r, row.trace.g, row.trace.b, 0.8)
          ctx.lineWidth = 1
          ctx.stroke()
          ctx.beginPath()
          ctx.arc(guideX, guideY, 2.5, 0, Math.PI * 2)
          ctx.fillStyle = row.trace
          ctx.fill()
        }
      }
      Connections {
        target: root
        function onSamplesChanged() {
          if (root.panelOpen) graph.requestPaint()
          if (graphHover.containsMouse) {
            root.cursorGraph = row
            root.cursorX = graphHover.mouseX
            root.cursorInsideGraph = true
            if (!root.controlHeld) {
              root.hoveredSeries = row.series
              root.hoveredSampleIndex = row.sampleIndexAt(graphHover.mouseX)
              root.hoveredIsPeak = false
            }
          }
        }
        function onPanelOpenChanged() { if (root.panelOpen) graph.requestPaint() }
        function onHoveredSeriesChanged() { if (root.panelOpen) graph.requestPaint() }
        function onHoveredSampleIndexChanged() { if (root.panelOpen) graph.requestPaint() }
      }
      MouseArea {
        id: graphHover
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.NoButton
        onPositionChanged: function(mouse) {
          root.cursorGraph = row
          root.cursorX = mouse.x
          root.cursorInsideGraph = true
          if (!root.controlHeld) {
            root.hoveredSeries = row.series
            root.hoveredSampleIndex = row.sampleIndexAt(mouse.x)
            root.hoveredIsPeak = false
          }
        }
        onExited: {
          if (root.cursorGraph === row) root.cursorInsideGraph = false
          if (!root.controlHeld && root.hoveredSeries === row.series) {
            root.hoveredSeries = ""
            root.hoveredSampleIndex = -1
            root.hoveredIsPeak = false
          }
        }
      }
      onWidthChanged: requestPaint()
      onHeightChanged: requestPaint()
    }
  }

  function open() { panelOpen = true }
  function close() { panelOpen = false }
  readonly property bool opened: panelOpen
}
