import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Omanews: Hacker News triage in the bar. A news glyph with an unread badge,
// and an anchored dropdown in the style of the first-party Agents panel:
// tab row (Top / New / Best), uppercase section labels (TODAY / EARLIER),
// title rows with a muted points column and a muted meta sub-line.
Panel {
  id: root
  moduleName: "vighnesh.omanews"
  ipcTarget: "vighnesh.omanews"
  manageIpc: false

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color selectedBackground: Color.menu.selectedBackground
  readonly property color selectedText: Color.menu.selectedText
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string helperPath: Qt.resolvedUrl("helper.sh").toString().replace("file://", "")

  readonly property var tabs: ["top", "new", "best"]
  property string tab: "top"
  // Per-tab story caches so switching tabs is instant after the first load.
  property var storiesByTab: ({ top: [], new: [], best: [] })
  property var seenIds: ({})
  property bool loading: false
  property bool offline: false

  property int selectedIndex: 0
  property bool cursorActive: false
  property double nowMs: Date.now()

  readonly property var stories: storiesByTab[tab] || []
  // Split at local midnight; both halves keep their API order.
  readonly property double dayStartS: {
    var d = new Date(root.nowMs)
    d.setHours(0, 0, 0, 0)
    return d.getTime() / 1000
  }
  readonly property var todayStories: stories.filter(function(s) { return s.time >= root.dayStartS })
  readonly property var earlierStories: stories.filter(function(s) { return s.time < root.dayStartS })
  // Selection walks today first, then earlier — same as the visual order.
  readonly property var orderedStories: todayStories.concat(earlierStories)

  readonly property int unreadCount: {
    var top = storiesByTab.top || []
    var n = 0
    for (var i = 0; i < top.length; i++) if (!seenIds[top[i].id]) n++
    return n
  }

  function isRead(id) { return seenIds[id] === true }

  function markRead(ids) {
    var next = {}
    for (var k in seenIds) next[k] = true
    for (var i = 0; i < ids.length; i++) next[ids[i]] = true
    seenIds = next
    Quickshell.execDetached(["bash", root.helperPath, "seen"].concat(ids.map(String)))
  }

  function markAllRead() {
    markRead(root.stories.map(function(s) { return s.id }))
  }

  function refresh(tabName) {
    if (listProc.running) return
    root.loading = true
    listProc.fetchTab = tabName || root.tab
    listProc.running = true
  }

  function selectTab(index) {
    var wrapped = ((index % tabs.length) + tabs.length) % tabs.length
    if (tabs[wrapped] === tab) return
    tab = tabs[wrapped]
    selectedIndex = 0
    if (panelFlick) panelFlick.contentY = 0
    if ((storiesByTab[tab] || []).length === 0) refresh(tab)
  }

  function moveCursor(dy) {
    if (orderedStories.length === 0) return
    cursorActive = true
    selectedIndex = Math.max(0, Math.min(orderedStories.length - 1, selectedIndex + dy))
    ensureVisible(selectedIndex)
  }

  function ensureVisible(index) {
    var item = index < todayStories.length
      ? todayRepeater.itemAt(index)
      : earlierRepeater.itemAt(index - todayStories.length)
    if (!item || !panelFlick) return
    var y = item.mapToItem(column, 0, 0).y
    if (y < panelFlick.contentY)
      panelFlick.contentY = Math.max(0, y - Style.space(8))
    else if (y + item.height > panelFlick.contentY + panelFlick.height)
      panelFlick.contentY = Math.min(Math.max(0, panelFlick.contentHeight - panelFlick.height),
                                     y + item.height - panelFlick.height + Style.space(8))
  }

  function openStory(story, comments) {
    if (!story) return
    Quickshell.execDetached(["xdg-open", comments ? story.hnUrl : story.url])
    markRead([story.id])
  }

  function activateSelection(comments) {
    if (cursorActive && selectedIndex < orderedStories.length)
      openStory(orderedStories[selectedIndex], comments)
  }

  function ageText(timeS) {
    var s = Math.max(0, root.nowMs / 1000 - timeS)
    var m = Math.floor(s / 60)
    var h = Math.floor(m / 60)
    var d = Math.floor(h / 24)
    if (d > 0) return d + "d ago"
    if (h > 0) return h + "h ago"
    return Math.max(1, m) + "m ago"
  }

  function metaText(story) {
    return story.domain + " · " + story.comments + " comments · " + ageText(story.time)
  }

  visible: true
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (opened) {
    cursorActive = false
    selectedIndex = 0
    nowMs = Date.now()
    if (panelFlick) panelFlick.contentY = 0
    if (root.stories.length === 0) refresh()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  Process {
    id: listProc
    property string fetchTab: "top"
    command: ["bash", root.helperPath, "list", fetchTab, "30"]
    stdout: StdioCollector {
      id: listOut
      waitForEnd: true
    }
    onExited: function(exitCode) {
      root.loading = false
      if (exitCode !== 0) {
        root.offline = true
        return
      }
      try {
        var data = JSON.parse(listOut.text)
        var next = {}
        for (var t in root.storiesByTab) next[t] = root.storiesByTab[t]
        next[listProc.fetchTab] = data.stories || []
        root.storiesByTab = next
        var seen = {}
        var list = data.seen || []
        for (var i = 0; i < list.length; i++) seen[list[i]] = true
        // Keep ids marked read locally since the fetch started.
        for (var k in root.seenIds) seen[k] = true
        root.seenIds = seen
        root.offline = false
      } catch (e) {
        console.warn("omanews: bad json from helper: " + e)
        root.offline = true
      }
    }
  }

  // Badge refresh: the top tab every 15 minutes.
  Timer {
    interval: 900000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh("top")
  }

  // Keeps the "3h ago" lines honest while the panel sits open.
  Timer {
    interval: 60000
    running: root.opened
    repeat: true
    onTriggered: root.nowMs = Date.now()
  }

  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { root.refresh(""); return "ok" }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰎕"
    tooltipText: root.unreadCount > 0
      ? root.unreadCount + " new Hacker News stories"
      : "Hacker News"
    onPressed: root.toggle()

    Rectangle {
      visible: root.unreadCount > 0
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.topMargin: Style.space(2)
      width: Math.max(height, badgeText.implicitWidth + Style.space(6))
      height: badgeText.implicitHeight + Style.space(2)
      radius: height / 2
      color: root.bar ? root.bar.urgent : Color.urgent

      Text {
        id: badgeText
        anchors.centerIn: parent
        text: root.unreadCount > 99 ? "99+" : String(root.unreadCount)
        color: Color.popups.background
        font.family: root.fontFamily
        font.pixelSize: Math.round(Style.font.caption * 0.8)
        font.bold: true
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(560))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent

      onMoveRequested: function(dx, dy) {
        if (dx !== 0) root.selectTab(root.tabs.indexOf(root.tab) + dx)
        if (dy !== 0) root.moveCursor(dy)
      }
      onActivateRequested: root.activateSelection(false)
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.selectTab(root.tabs.indexOf(root.tab) + direction) }
      onTextKey: function(t) {
        if (t === "r") root.refresh("")
        else if (t === "R") root.markAllRead()
        else if (t === "c") root.activateSelection(true)
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          // ---------- Tab switch ----------
          Row {
            id: tabSwitch
            width: parent.width
            spacing: Style.spacing.md

            readonly property real cellWidth: (width - spacing * (root.tabs.length - 1)) / root.tabs.length

            Repeater {
              model: root.tabs

              Button {
                required property string modelData
                required property int index

                width: tabSwitch.cellWidth
                text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                selected: modelData === root.tab
                bordered: true
                foreground: root.foreground
                fontFamily: root.fontFamily
                fontSize: Style.font.bodySmall
                verticalPadding: Style.spacing.controlPaddingY
                onClicked: root.selectTab(index)
              }
            }
          }

          // ---------- Status line ----------
          Text {
            visible: root.loading || root.offline
            width: parent.width
            text: root.loading ? "refreshing…" : "offline — showing cached stories"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Text {
            visible: !root.loading && root.stories.length === 0
            width: parent.width
            topPadding: Style.space(24)
            text: "No stories loaded.\nPress r to refresh."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
          }

          // ---------- Today ----------
          Column {
            visible: root.todayStories.length > 0
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              width: parent.width
              text: "TODAY"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Repeater {
              id: todayRepeater
              model: root.todayStories

              StoryRow {
                required property var modelData
                required property int index
                width: parent.width
                story: modelData
                globalIndex: index
              }
            }
          }

          PanelSeparator {
            visible: root.todayStories.length > 0 && root.earlierStories.length > 0
            foreground: root.foreground
          }

          // ---------- Earlier ----------
          Column {
            visible: root.earlierStories.length > 0
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              width: parent.width
              text: "EARLIER"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Repeater {
              id: earlierRepeater
              model: root.earlierStories

              StoryRow {
                required property var modelData
                required property int index
                width: parent.width
                story: modelData
                globalIndex: root.todayStories.length + index
              }
            }
          }

          Text {
            width: parent.width
            topPadding: Style.space(2)
            text: "enter open · c comments · r refresh · shift+r mark read"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
          }
        }
      }
    }
  }

  // One story: highlighted while unread, title with a right-aligned muted
  // points column, and a muted meta sub-line (domain · comments · age).
  component StoryRow: Item {
    id: storyRow
    property var story: null
    property int globalIndex: 0

    readonly property bool unread: story && !root.isRead(story.id)
    readonly property bool hasCursor: root.cursorActive && globalIndex === root.selectedIndex

    implicitHeight: rowContent.implicitHeight + Style.space(10)

    Rectangle {
      anchors.fill: parent
      radius: Style.cornerRadius
      color: storyRow.hasCursor || rowMouse.containsMouse
        ? root.selectedBackground
        : (storyRow.unread ? Qt.rgba(root.selectedBackground.r, root.selectedBackground.g,
                                     root.selectedBackground.b, root.selectedBackground.a * 0.45)
                           : "transparent")
    }

    Column {
      id: rowContent
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(2)

      Item {
        width: parent.width
        implicitHeight: Math.max(titleText.implicitHeight, pointsText.implicitHeight)

        Text {
          id: titleText
          text: storyRow.story ? storyRow.story.title : ""
          color: storyRow.hasCursor || rowMouse.containsMouse ? root.selectedText : root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.bold: storyRow.unread
          elide: Text.ElideRight
          anchors.left: parent.left
          anchors.right: pointsText.left
          anchors.rightMargin: Style.spacing.sm
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          id: pointsText
          text: storyRow.story ? storyRow.story.score + "p" : ""
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
        }
      }

      Item {
        width: parent.width
        implicitHeight: metaLine.implicitHeight

        Text {
          id: metaLine
          text: storyRow.story ? root.metaText(storyRow.story) : ""
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
          anchors.left: parent.left
          anchors.right: parent.right
        }

        // Click the comment-count region of the sub-line for the HN thread.
        MouseArea {
          anchors.left: parent.left
          anchors.top: parent.top
          anchors.bottom: parent.bottom
          width: Math.min(parent.width, metaLine.implicitWidth)
          cursorShape: Qt.PointingHandCursor
          onClicked: root.openStory(storyRow.story, true)
        }
      }
    }

    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      z: -1
      onContainsMouseChanged: if (containsMouse) {
        root.cursorActive = true
        root.selectedIndex = storyRow.globalIndex
      }
      onClicked: root.openStory(storyRow.story, false)
    }
  }
}
