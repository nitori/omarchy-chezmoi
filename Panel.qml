import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// chezmoi in the bar: how the config repository, its remote and the managed
// files stand to each other, and one button per step to bring them together.
//
// Checking is all that happens by itself: a `git fetch` at start, every
// `fetchMinutes`, and when the panel opens. Pulling, applying, re-adding,
// committing and pushing each wait for their own button, and none of them
// does another's work: a pull never applies, a re-add never commits.
//
// All the work happens in the `chezmoi-sync` helper beside this file
// (bin/chezmoi-sync), which reports as JSON on stdout. This panel only starts
// it and draws what it says.
Panel {
  id: root
  moduleName: "nitori.chezmoi"
  ipcTarget: "chezmoi"
  // Answered below, so `refresh` can sit beside open, close and toggle.
  manageIpc: false

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string helper: Qt.resolvedUrl("bin/chezmoi-sync").toString().replace(/^file:\/\//, "")

  // How often to ask the remote what is new. 0 never asks in the background.
  property int fetchMinutes: 30

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color added: "#5fb760"
  readonly property color dotColor: "#E11414"
  // The dot, as a share of the icon size.
  property real dotScale: 0.38
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // ---- State -----------------------------------------------------------------

  property bool loaded: false
  property string statusError: ""
  property bool isGit: false
  property bool hasRemote: false
  property string branch: ""
  property string upstream: ""
  property int ahead: 0
  property int behind: 0
  property bool rebase: false
  property var dirty: []
  property var conflicts: []
  property var incoming: []
  property var outgoing: []
  property var files: []
  property string filesError: ""
  property string fetchError: ""
  property double lastFetchMs: 0
  property double nowMs: Date.now()

  // The one change in flight, and what the last one said.
  property string actionError: ""
  // Steps that lose something take a second click on the same button.
  property string armed: ""

  property string expandedPath: ""
  property var diffLines: []
  property bool diffTruncated: false
  property string diffError: ""

  property int rowIndex: 0
  property bool cursorActive: false

  readonly property bool busy: actionProc.running
  readonly property int incomingFiles: files.filter(function(f) { return f.kind === "incoming" }).length
  readonly property int localFiles: files.filter(function(f) { return f.kind === "local" }).length
  readonly property int bothFiles: files.filter(function(f) { return f.kind === "both" }).length
  // Anything that is not the same everywhere: the bar's dot.
  readonly property bool attention: loaded && statusError === ""
    && (behind > 0 || ahead > 0 || dirty.length > 0 || files.length > 0 || rebase)

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Helper output ---------------------------------------------------------

  // Everything the helper prints is treated as untrusted: bounded, coerced,
  // and only ever shown as plain text.
  function clean(value, max) {
    return String(value === undefined || value === null ? "" : value).slice(0, max || 80)
  }

  function count(value) { return Math.max(0, Math.min(9999, Number(value) || 0)) }

  function commitRows(list) {
    if (!Array.isArray(list)) return []
    return list.slice(0, 20).map(function(c) { return { hash: clean(c.hash, 16), subject: clean(c.subject, 200) } })
  }

  function applyStatus(text) {
    var data = null
    try { data = JSON.parse(text) } catch (e) {}
    root.loaded = true
    if (!data || typeof data !== "object") {
      root.statusError = strings.t("error.helper")
      return
    }
    if (data.ok !== true) {
      root.statusError = clean(data.error, 200) || strings.t("error.helper")
      return
    }
    root.statusError = ""
    root.isGit = data.git === true
    root.hasRemote = data.remote === true
    root.branch = clean(data.branch, 80)
    root.upstream = clean(data.upstream, 120)
    root.ahead = count(data.ahead)
    root.behind = count(data.behind)
    root.rebase = data.rebase === true
    root.dirty = (Array.isArray(data.dirty) ? data.dirty : []).slice(0, 200).map(function(d) {
      return { path: clean(d.path, 400), code: clean(d.code, 4) }
    })
    root.conflicts = (Array.isArray(data.conflicts) ? data.conflicts : []).slice(0, 200).map(function(p) {
      return clean(p, 400)
    })
    root.incoming = commitRows(data.incoming)
    root.outgoing = commitRows(data.outgoing)
    root.files = (Array.isArray(data.files) ? data.files : []).slice(0, 200).map(function(f) {
      return {
        path: clean(f.path, 1024),
        name: clean(f.name, 1024),
        kind: ["local", "incoming", "both"].indexOf(f.kind) >= 0 ? f.kind : "local"
      }
    }).filter(function(f) { return f.path.charAt(0) === "/" })
    root.filesError = clean(data.filesError, 200)
    if (data.fetched === true) {
      root.lastFetchMs = Date.now()
      root.fetchError = ""
    } else if (data.fetchError) {
      root.fetchError = clean(data.fetchError, 200)
    }
    root.nowMs = Date.now()
    root.rowIndex = Math.max(0, Math.min(root.rowIndex, root.files.length - 1))
    if (root.expandedPath !== "" && !root.files.some(function(f) { return f.path === root.expandedPath })) {
      root.expandedPath = ""
      root.diffLines = []
    }
  }

  function applyDiff(text) {
    var data = null
    try { data = JSON.parse(text) } catch (e) {}
    if (!data || data.ok !== true || !Array.isArray(data.lines)) {
      root.diffError = data && data.error ? clean(data.error, 200) : strings.t("error.helper")
      root.diffLines = []
      return
    }
    if (clean(data.path, 1024) !== root.expandedPath) return
    root.diffError = ""
    root.diffTruncated = data.truncated === true
    root.diffLines = data.lines.slice(0, 400).map(function(line) { return clean(line, 400) })
  }

  function applyAction(text) {
    var data = null
    var lines = text.trim().split("\n")
    try { data = JSON.parse(lines[lines.length - 1]) } catch (e) {}
    if (data && data.ok === true) return
    root.actionError = data && data.error ? clean(data.error, 200) : strings.t("error.action")
  }

  // ---- Actions ---------------------------------------------------------------

  // Reads the state. With fetch it also asks the remote what is new, which
  // changes no file here or there.
  function refresh(fetch) {
    if (statusProc.running) return
    statusProc.command = fetch ? [root.helper, "status", "--fetch"] : [root.helper, "status"]
    statusProc.running = true
  }

  // One change at a time. `key` names the button, for the second click.
  function act(key, confirm, args) {
    if (root.busy) return
    if (confirm && root.armed !== key) {
      root.armed = key
      return
    }
    root.armed = ""
    root.actionError = ""
    actionProc.command = [root.helper].concat(args)
    actionProc.running = true
  }

  function pull() { act("pull", false, ["pull"]) }
  function push() { act("push", false, ["push"]) }
  function abortRebase() { act("abort", true, ["rebase-abort"]) }

  // Apply overwrites the file here: edits made here would be gone.
  function applyFile(file) { act("apply:" + file.path, file.kind !== "incoming", ["apply", file.path]) }
  // Re-add overwrites the repository's copy: its newer version would be gone
  // from the working copy (git still has it).
  function readdFile(file) { act("readd:" + file.path, file.kind !== "local", ["re-add", file.path]) }

  function pathsOf(kind) {
    return root.files.filter(function(f) { return f.kind === kind }).map(function(f) { return f.path })
  }
  function applyIncoming() { if (root.incomingFiles > 0) act("applyIncoming", false, ["apply"].concat(pathsOf("incoming"))) }
  function readdLocal() { if (root.localFiles > 0) act("readdLocal", false, ["re-add"].concat(pathsOf("local"))) }

  function commit() {
    var message = commitField.text.trim()
    if (message === "" || root.dirty.length === 0) return
    act("commit", false, ["commit", message])
    commitField.text = ""
    keyCatcher.forceActiveFocus()
  }

  // These open a terminal and leave the panel.
  function mergeFile(file) {
    Quickshell.execDetached([root.helper, "merge", file.path])
    root.close()
  }
  function askAi(path) {
    Quickshell.execDetached(path ? [root.helper, "ask", path] : [root.helper, "ask"])
    root.close()
  }
  function openTerminal() {
    Quickshell.execDetached([root.helper, "terminal"])
    root.close()
  }

  function toggleDiff(file) {
    if (root.expandedPath === file.path) {
      root.expandedPath = ""
      root.diffLines = []
      return
    }
    if (diffProc.running) return
    root.expandedPath = file.path
    root.diffLines = []
    root.diffError = ""
    root.diffTruncated = false
    // An edit made here reads best as what it adds to the repository.
    diffProc.command = file.kind === "local" ? [root.helper, "diff", "--reverse", file.path] : [root.helper, "diff", file.path]
    diffProc.running = true
  }

  function fileAtCursor() {
    return root.cursorActive && root.rowIndex < root.files.length ? root.files[root.rowIndex] : null
  }

  function moveCursor(dx, dy) {
    if (dy === 0 || root.files.length === 0) return
    if (!root.cursorActive) root.cursorActive = true
    else root.rowIndex = Math.max(0, Math.min(root.files.length - 1, root.rowIndex + dy))
    root.armed = ""
    Qt.callLater(root.scrollCursorIntoView)
  }

  function scrollCursorIntoView() {
    var item = fileRepeater.itemAt(root.rowIndex)
    if (!item) return
    var top = item.mapToItem(column, 0, 0).y
    var bottom = top + item.height
    if (top < flick.contentY) flick.contentY = Math.max(0, top - Style.space(4))
    else if (bottom > flick.contentY + flick.height) flick.contentY = bottom - flick.height + Style.space(4)
  }

  // ---- Text ------------------------------------------------------------------

  function number(value) { return Commons.I18n.formatNumber(value, 0) }

  function ago(ms) {
    if (ms <= 0) return strings.t("ago.never")
    var minutes = Math.floor((root.nowMs - ms) / 60000)
    if (minutes < 1) return strings.t("ago.now")
    if (minutes < 60) return strings.tn("ago.minutes", minutes).arg(number(minutes))
    var hours = Math.floor(minutes / 60)
    return strings.tn("ago.hours", hours).arg(number(hours))
  }

  readonly property string summary: {
    if (root.statusError !== "") return root.statusError
    if (!root.loaded) return strings.t("summary.loading")
    if (root.rebase) return strings.t("summary.rebase")
    var parts = []
    if (root.behind > 0) parts.push(strings.tn("summary.behind", root.behind).arg(number(root.behind)))
    if (root.ahead > 0) parts.push(strings.tn("summary.ahead", root.ahead).arg(number(root.ahead)))
    if (root.dirty.length > 0) parts.push(strings.tn("summary.dirty", root.dirty.length).arg(number(root.dirty.length)))
    if (root.files.length > 0) parts.push(strings.tn("summary.files", root.files.length).arg(number(root.files.length)))
    return parts.length ? parts.join(" · ") : strings.t("summary.clean")
  }

  readonly property string remoteCaption: {
    if (!root.isGit) return strings.t("remote.noGit")
    if (!root.hasRemote || root.upstream === "") return strings.t("remote.none")
    var state = root.behind > 0 && root.ahead > 0
      ? strings.t("remote.diverged").arg(number(root.behind)).arg(number(root.ahead))
      : root.behind > 0 ? strings.tn("remote.behind", root.behind).arg(number(root.behind))
      : root.ahead > 0 ? strings.tn("remote.ahead", root.ahead).arg(number(root.ahead))
      : strings.t("remote.synced")
    return state + " · " + strings.t("remote.checked").arg(root.ago(root.lastFetchMs))
  }

  readonly property string pullTip: root.rebase ? strings.t("tip.rebaseFirst")
    : root.dirty.length > 0 ? strings.t("tip.commitFirst")
    : root.behind === 0 ? strings.t("tip.nothingToPull")
    : strings.t("tip.pull")

  readonly property string pushTip: root.rebase ? strings.t("tip.rebaseFirst")
    : root.ahead === 0 ? strings.t("tip.nothingToPush")
    : root.behind > 0 ? strings.t("tip.pullFirst")
    : strings.t("tip.push")

  function dirtyCaption() {
    var names = root.dirty.slice(0, 3).map(function(d) { return d.path })
    var more = root.dirty.length - names.length
    var text = names.join(", ")
    return more > 0 ? strings.t("repo.more").arg(text).arg(number(more)) : text
  }

  function kindCaption(file) {
    if (root.armed === "apply:" + file.path) return strings.t("confirm.apply")
    if (root.armed === "readd:" + file.path) return strings.t("confirm.readd")
    return strings.t("kind." + file.kind)
  }

  function diffCaption(file) {
    return strings.t("diff." + file.kind)
  }

  // ---- Lifecycle -------------------------------------------------------------

  // omarchy-shell chezmoi toggle | refresh — handy for keybindings.
  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { root.refresh(true); return "ok" }
  }

  Component.onCompleted: refresh(root.fetchMinutes > 0)

  onOpenedChanged: {
    armed = ""
    if (!opened) return
    actionError = ""
    cursorActive = false
    rowIndex = 0
    flick.contentY = 0
    nowMs = Date.now()
    // A fetch a moment ago is still good.
    refresh(Date.now() - lastFetchMs > 60000)
  }

  Timer {
    interval: Math.max(1, root.fetchMinutes) * 60000
    repeat: true
    running: root.fetchMinutes > 0
    onTriggered: root.refresh(true)
  }

  Process {
    id: statusProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyStatus(text)
    }
  }

  Process {
    id: diffProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyDiff(text)
    }
  }

  Process {
    id: actionProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyAction(text)
    }
    onExited: function(exitCode) {
      // What changed is all local now: no need to ask the remote again.
      root.expandedPath = ""
      root.diffLines = []
      Qt.callLater(function() { root.refresh(false) })
    }
  }

  // ---- Bar -------------------------------------------------------------------

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\u{F04E6}"
    tooltipText: root.opened ? "" : strings.t("tooltip").arg(root.summary)
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) root.refresh(true)
      else root.toggle()
    }

    // Something is not the same everywhere: a dot in the eye of the arrows.
    Rectangle {
      visible: root.attention
      readonly property real d: Math.max(4, Math.round(Style.bar.iconSize * root.dotScale))
      width: d
      height: d
      radius: d / 2
      x: (parent.width - d) / 2
      y: (parent.height - d) / 2
      color: root.dotColor
    }
  }

  // ---- Panel -----------------------------------------------------------------

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(460))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(680))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: { var file = root.fileAtCursor(); if (file) root.toggleDiff(file) }
      onCloseRequested: root.close()
      // While the commit message is being typed, the keys are its own.
      blocked: commitField.activeFocus
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        var key = t.toLowerCase()
        var file = root.fileAtCursor()
        if (key === "r") root.refresh(true)
        else if (key === "a" && file) root.applyFile(file)
        else if (key === "e" && file) root.readdFile(file)
        else if (key === "m" && file && file.kind === "both") root.mergeFile(file)
        else if (key === "h") root.askAi(file ? file.path : "")
      }

      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        Controls.ScrollBar.vertical: Controls.ScrollBar { policy: Controls.ScrollBar.AsNeeded }

        Column {
          id: column
          x: Style.space(2)
          width: flick.width - Style.space(4)
          spacing: Style.space(12)

          // Title, one status line, and what is always at hand.
          Item {
            width: parent.width
            implicitHeight: Math.max(heading.implicitHeight, headerButtons.implicitHeight)

            Column {
              id: heading
              anchors.left: parent.left
              anchors.right: headerButtons.left
              anchors.rightMargin: Style.space(12)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              Text {
                textFormat: Text.PlainText
                text: strings.t("title")
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.subtitle
                font.bold: true
              }

              Text {
                textFormat: Text.PlainText
                width: parent.width
                text: root.summary
                color: root.statusError !== "" ? root.urgent : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
                maximumLineCount: 3
                elide: Text.ElideRight
              }
            }

            Row {
              id: headerButtons
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              PanelActionButton {
                iconText: "\u{F06A9}"
                tooltipText: strings.t("action.ask")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.askAi("")
              }

              PanelActionButton {
                iconText: "\u{F018D}"
                tooltipText: strings.t("action.terminal")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.openTerminal()
              }

              PanelActionButton {
                iconText: "\u{F0450}"
                tooltipText: strings.t("action.refresh")
                foreground: root.foreground
                fontFamily: root.fontFamily
                enabled: !statusProc.running
                opacity: enabled ? 1.0 : 0.4
                onClicked: root.refresh(true)
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: root.actionError !== ""
            width: parent.width
            text: root.actionError
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
          }

          // ---- Remote --------------------------------------------------------

          Column {
            visible: root.loaded && root.statusError === ""
            width: parent.width
            spacing: Style.space(6)

            SectionTitle { text: strings.t("remote.title") }

            Item {
              width: parent.width
              implicitHeight: Math.max(remoteLabels.implicitHeight, remoteButtons.implicitHeight)

              Column {
                id: remoteLabels
                anchors.left: parent.left
                anchors.right: remoteButtons.left
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(1)

                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  text: root.upstream !== "" ? strings.t("remote.branches").arg(root.branch).arg(root.upstream) : root.branch
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  font.bold: true
                  elide: Text.ElideRight
                }

                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  text: root.remoteCaption
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  wrapMode: Text.Wrap
                }
              }

              Row {
                id: remoteButtons
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(2)

                PanelActionButton {
                  iconText: "\u{F01DA}"
                  tooltipText: root.pullTip
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  enabled: !root.busy && !root.rebase && root.behind > 0 && root.dirty.length === 0
                  opacity: enabled ? 1.0 : 0.4
                  onClicked: root.pull()
                }

                PanelActionButton {
                  iconText: "\u{F0552}"
                  tooltipText: root.pushTip
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  enabled: !root.busy && !root.rebase && root.ahead > 0 && root.behind === 0
                  opacity: enabled ? 1.0 : 0.4
                  onClicked: root.push()
                }
              }
            }

            Text {
              textFormat: Text.PlainText
              visible: root.fetchError !== ""
              width: parent.width
              text: strings.t("remote.fetchFailed").arg(root.fetchError)
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }

            Repeater {
              model: root.incoming.slice(0, 5)
              CommitLine { arrow: "\u2193" }
            }

            Repeater {
              model: root.outgoing.slice(0, 5)
              CommitLine { arrow: "\u2191" }
            }

            // A pull that stopped half-way.
            Column {
              visible: root.rebase
              width: parent.width
              spacing: Style.space(6)

              Text {
                textFormat: Text.PlainText
                width: parent.width
                text: root.armed === "abort" ? strings.t("confirm.abort")
                  : root.conflicts.length > 0 ? strings.t("rebase.conflicts").arg(root.conflicts.slice(0, 4).join(", "))
                  : strings.t("rebase.hint")
                color: root.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
              }

              Row {
                spacing: Style.space(6)

                TextButton { text: strings.t("action.ask"); onClicked: root.askAi("") }
                TextButton { text: strings.t("action.terminal"); onClicked: root.openTerminal() }
                TextButton { text: strings.t("action.abort"); enabled: !root.busy; onClicked: root.abortRebase() }
              }
            }
          }

          // ---- Repository ----------------------------------------------------

          PanelSeparator { visible: repoSection.visible; foreground: root.foreground }

          Column {
            id: repoSection
            visible: root.loaded && root.statusError === "" && root.dirty.length > 0 && !root.rebase
            width: parent.width
            spacing: Style.space(6)

            SectionTitle { text: strings.t("repo.title") }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: root.dirtyCaption()
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }

            Item {
              width: parent.width
              implicitHeight: Math.max(commitField.implicitHeight, commitButton.implicitHeight)

              TextField {
                id: commitField
                anchors.left: parent.left
                anchors.right: commitButton.left
                anchors.rightMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter
                enabled: !root.busy
                placeholderText: strings.t("repo.message")
                foreground: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                maximumLength: 300

                // Enter and Escape stop here, or the panel would act on them too.
                Keys.onReturnPressed: function(event) { root.commit(); event.accepted = true }
                Keys.onEnterPressed: function(event) { root.commit(); event.accepted = true }
                Keys.onEscapePressed: function(event) { keyCatcher.forceActiveFocus(); event.accepted = true }
              }

              TextButton {
                id: commitButton
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("action.commit")
                enabled: !root.busy && commitField.text.trim() !== ""
                onClicked: root.commit()
              }
            }
          }

          // ---- Files ---------------------------------------------------------

          PanelSeparator { visible: root.loaded && root.statusError === ""; foreground: root.foreground }

          Column {
            visible: root.loaded && root.statusError === ""
            width: parent.width
            spacing: Style.space(6)

            Item {
              width: parent.width
              implicitHeight: Math.max(filesTitle.implicitHeight, batchButtons.implicitHeight)

              SectionTitle {
                id: filesTitle
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("files.title")
              }

              Row {
                id: batchButtons
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(6)

                TextButton {
                  visible: root.incomingFiles > 1
                  enabled: !root.busy
                  text: strings.t("action.applyIncoming").arg(root.number(root.incomingFiles))
                  onClicked: root.applyIncoming()
                }

                TextButton {
                  visible: root.localFiles > 1
                  enabled: !root.busy
                  text: strings.t("action.readdLocal").arg(root.number(root.localFiles))
                  onClicked: root.readdLocal()
                }
              }
            }

            Text {
              textFormat: Text.PlainText
              visible: root.filesError !== ""
              width: parent.width
              text: root.filesError
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }

            Column {
              width: parent.width
              spacing: Style.space(2)

              Repeater {
                id: fileRepeater
                model: root.files
                FileRow {}
              }
            }

            Text {
              textFormat: Text.PlainText
              visible: root.files.length === 0 && root.filesError === ""
              width: parent.width
              text: strings.t("files.empty")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              wrapMode: Text.Wrap
              topPadding: Style.space(4)
              bottomPadding: Style.space(4)
            }
          }
        }
      }
    }
  }

  // ---- Pieces ----------------------------------------------------------------

  component SectionTitle: Text {
    textFormat: Text.PlainText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    font.bold: true
    font.letterSpacing: 1.2
    font.capitalization: Font.AllUppercase
  }

  component TextButton: Controls.Button {
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
  }

  component CommitLine: Text {
    required property var modelData
    property string arrow: ""
    textFormat: Text.PlainText
    width: parent ? parent.width : implicitWidth
    text: arrow + " " + modelData.hash + "  " + modelData.subject
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    elide: Text.ElideRight
  }

  // One file that differs, its three ways out, and its diff when opened.
  component FileRow: Column {
    id: fileRow
    required property var modelData
    required property int index
    readonly property var file: modelData
    readonly property bool expanded: root.expandedPath === file.path
    readonly property bool applyArmed: root.armed === "apply:" + file.path
    readonly property bool readdArmed: root.armed === "readd:" + file.path

    width: parent ? parent.width : implicitWidth
    spacing: Style.space(2)

    CursorSurface {
      id: surface
      width: parent.width
      hasCursor: root.cursorActive && root.rowIndex === fileRow.index
      current: fileRow.expanded
      foreground: root.foreground
      implicitHeight: fileLabels.implicitHeight + Style.spacing.rowPaddingX

      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: { root.cursorActive = true; root.rowIndex = fileRow.index }
        onClicked: root.toggleDiff(fileRow.file)
      }

      RowLayout {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.leftMargin: Style.space(10)
        anchors.rightMargin: Style.space(6)
        spacing: Style.space(4)

        ColumnLayout {
          id: fileLabels
          Layout.fillWidth: true
          spacing: Style.space(1)

          Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: fileRow.file.name
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
            elide: Text.ElideMiddle
          }

          Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: root.kindCaption(fileRow.file)
            color: fileRow.applyArmed || fileRow.readdArmed || fileRow.file.kind === "both" ? root.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }

        PanelActionButton {
          visible: fileRow.file.kind === "both"
          iconText: "\u{F062D}"
          tooltipText: strings.t("action.merge")
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.mergeFile(fileRow.file)
        }

        PanelActionButton {
          iconText: "\u{F0A4D}"
          tooltipText: fileRow.readdArmed ? strings.t("confirm.again") : strings.t("action.readd")
          foreground: fileRow.readdArmed ? root.urgent : root.foreground
          hoverColor: fileRow.file.kind === "local" ? root.foreground : root.urgent
          fontFamily: root.fontFamily
          enabled: !root.busy && !root.rebase
          opacity: enabled ? 1.0 : 0.4
          onClicked: root.readdFile(fileRow.file)
        }

        PanelActionButton {
          iconText: "\u{F0965}"
          tooltipText: fileRow.applyArmed ? strings.t("confirm.again") : strings.t("action.apply")
          foreground: fileRow.applyArmed ? root.urgent : root.foreground
          hoverColor: fileRow.file.kind === "incoming" ? root.foreground : root.urgent
          fontFamily: root.fontFamily
          enabled: !root.busy && !root.rebase
          opacity: enabled ? 1.0 : 0.4
          onClicked: root.applyFile(fileRow.file)
        }
      }
    }

    Rectangle {
      visible: fileRow.expanded
      width: parent.width
      implicitHeight: diffColumn.implicitHeight + Style.space(12)
      radius: Style.space(4)
      color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.05)

      Column {
        id: diffColumn
        x: Style.space(8)
        y: Style.space(6)
        width: parent.width - Style.space(16)
        spacing: 0

        Text {
          textFormat: Text.PlainText
          width: parent.width
          text: root.diffError !== "" ? root.diffError
            : diffProc.running ? strings.t("summary.loading")
            : root.diffCaption(fileRow.file)
          color: root.diffError !== "" ? root.urgent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
          bottomPadding: Style.space(4)
        }

        Repeater {
          model: fileRow.expanded ? root.diffLines : []

          Text {
            required property string modelData
            textFormat: Text.PlainText
            width: parent ? parent.width : implicitWidth
            text: modelData === "" ? " " : modelData
            color: modelData.charAt(0) === "+" ? root.added
              : modelData.charAt(0) === "-" ? root.urgent
              : modelData.charAt(0) === "@" ? root.dim
              : root.foreground
            opacity: modelData.charAt(0) === " " ? 0.75 : 1.0
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }

        Text {
          textFormat: Text.PlainText
          visible: fileRow.expanded && root.diffTruncated
          width: parent.width
          text: strings.t("diff.truncated")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          topPadding: Style.space(4)
        }
      }
    }
  }
}
