import Quickshell
import Quickshell.Wayland
import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import Quickshell.Services.SystemTray
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "TrayModel.js" as TrayModel

BarWidget {
  id: root
  moduleName: "omarchy.tray"

  // `expanded` tracks the pointer over the chevron so the flyout opens on hover.
  property bool expanded: false
  property bool iconPopupOpen: false
  property bool popupHovered: false
  // Set when a click dismisses the hover-opened flyout, so it stays shut until
  // the pointer leaves the chevron and comes back.
  property bool hoverSuppressed: false
  property bool managePopupOpen: false
  property bool trayMenuOpen: false
  property var activeTrayItem: null
  property var activeTrayAnchor: null
  // The chevron button on the bar, which the flyout anchors to.
  property Item chevronItem: null
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property var pinnedIds: settings.pinned instanceof Array ? settings.pinned : []
  readonly property var hiddenIds: settings.hidden instanceof Array ? settings.hidden : []
  readonly property var pinnedItems: bucket("pinned")
  readonly property var drawerItems: bucket("drawer")
  readonly property var allItems: bucket("all")
  readonly property int drawerCount: drawerItems.length
  readonly property int trayItemExtent: Style.bar.iconSlot
  readonly property int trayItemGap: 0
  readonly property int trayJoinGap: 0
  // Sizes for icons laid out in the drop-down flyout.
  readonly property int popupItemExtent: Style.space(34)
  readonly property int popupIconExtent: Style.space(18)
  readonly property int popupGridSpacing: Style.space(2)
  // Bar widgets dragged into the tray section live in the flyout after the
  // app icons. The bar draws them into sectionHost.
  property Item sectionHost: null
  // The flyout lives in its own window, so it has no rectangle in the bar to
  // outline during a drag.
  readonly property var sectionShown: null
  readonly property int sectionCount: bar && bar.layoutConfig && Array.isArray(bar.layoutConfig.tray) ? bar.layoutConfig.tray.length : 0
  readonly property bool hasDrawer: allItems.length > 0 || sectionCount > 0 || barDragging
  readonly property bool barDragging: !!bar && bar.traySectionDragActive === true
  // Panels opened from an icon or from a tray-section widget keep the flyout
  // open so their anchor stays on screen.
  readonly property bool popupHoldOpen: trayMenuOpen || (!!bar && bar.traySectionPopoutOpen === true)
  // The mark under the bar sits under the icon whose menu is open. Icons in
  // the flyout live in another window, so the mark falls back to the tray.
  readonly property Item openPanelIndicatorItem: {
    if (!trayMenuOpen || !activeTrayAnchor) return null
    var anchorWindow = activeTrayAnchor.QsWindow ? activeTrayAnchor.QsWindow.window : null
    var ownWindow = root.QsWindow ? root.QsWindow.window : null
    return anchorWindow && ownWindow && anchorWindow === ownWindow ? activeTrayAnchor : null
  }
  // Kept for hosts that read the drawer's reveal progress for the panel mark.
  property real revealProgress: 0
  // Chevron points toward the flyout: down from a top bar, up from a bottom
  // bar, and sideways from a vertical bar.
  readonly property string chevronGlyph: {
    var position = bar ? bar.position : "top"
    if (root.vertical) return position === "left" ? "\uf054" : "\uf053"
    return position === "bottom" ? "\uf077" : "\uf078"
  }
  // The pinned icons sit against the tray's fixed edge with the chevron past
  // them. A centered tray keeps the end-fixed arrangement.
  readonly property bool fixedAtStart: fixedEdge === "start"
  // The edge the tray section's widgets grow from: the one the pinned icons
  // keep to, beside which the section opens.
  readonly property string sectionEdge: fixedAtStart ? "start" : "end"

  // Submenu drill-down state. QsMenuEntry.display() renders a *platform* menu,
  // which Quickshell refuses unless the shell root sets `//@ pragma
  // UseQApplication` - omarchy's shell.qml does not, so every submenu click was
  // a silent no-op ("Cannot display PlatformMenuEntry as quickshell was not
  // started in QApplication mode" in the shell log) and apps whose whole UI is
  // submenus, e.g. radiotray-ng's station list, were unusable. QsMenuEntry
  // inherits QsMenuHandle, so a child entry can feed a nested QsMenuOpener and
  // render inside this popup instead of going through the platform. Each level
  // keeps its own live opener: a child entry is owned by its parent opener's
  // model, so collapsing the stack to a single opener would destroy the very
  // entry being displayed (submenu turns up empty).
  property var submenuStack: []
  readonly property int submenuDepth: submenuStack.length
  readonly property string currentTitle: submenuDepth > 0 ? submenuStack[submenuDepth - 1].title : ""
  readonly property var currentChildren: submenuDepth > 0
    ? submenuStack[submenuDepth - 1].opener.children
    : trayMenuOpener.children

  // Changing level rebuilds the row delegates synchronously, so the next
  // row lands under a cursor that hasn't moved. Submenu clicks used to be
  // silent no-ops, which trained users to click them twice, and that second
  // click would now fire whatever entry took the spot. Ignore row clicks for
  // a beat after each level change; a deliberate follow-up click is slower.
  property bool menuLevelSettling: false

  Component {
    id: submenuOpenerComponent
    QsMenuOpener {}
  }

  Timer {
    id: menuLevelSettleTimer
    interval: 250
    onTriggered: root.menuLevelSettling = false
  }

  function settleMenuLevel() {
    menuLevelSettling = true
    menuLevelSettleTimer.restart()
  }

  function resetTrayMenu() {
    menuLevelSettling = false
    menuLevelSettleTimer.stop()
    // Flickable keeps its offset across a model swap whenever the new content
    // is still tall enough to hold it, so a menu dismissed while scrolled
    // would otherwise reopen part-way down with its first entries off screen.
    trayMenuFlick.contentY = 0
    // Clear the reactive stack before tearing anything down, so no binding can
    // read a partially-destroyed opener while this runs. Then destroy deepest
    // first: an inner opener's menu entry is owned by its parent's children
    // model, so destroying a parent first would invalidate an entry a still-
    // live child opener references.
    var openers = submenuStack
    submenuStack = []
    for (var i = openers.length - 1; i >= 0; i--) openers[i].opener.destroy()
  }

  function enterSubmenu(entry, title) {
    var opener = submenuOpenerComponent.createObject(root, { menu: entry })
    if (!opener) return
    var stack = submenuStack.slice()
    stack.push({ opener: opener, title: title })
    submenuStack = stack
    settleMenuLevel()
  }

  function leaveSubmenu() {
    if (submenuStack.length === 0) return
    var stack = submenuStack.slice()
    var top = stack.pop()
    submenuStack = stack
    top.opener.destroy()
    settleMenuLevel()
  }

  function close() {
    managePopupOpen = false
    trayMenuOpen = false
    iconPopupOpen = false
  }

  function openTrayMenu(item, anchorItem, mouse) {
    if (!item) return

    // Apps that draw their own context menu (Windows apps under Wine) publish
    // no D-Bus menu, and Quickshell can only show D-Bus menus. Ask the app
    // for its menu instead.
    if (!item.hasMenu) {
      root.dismissIconPopup()
      Util.execArgv(["omarchy-tray-context-menu", item.id])
      return
    }

    if (!item.menu) {
      var anchorWindow = anchorItem.QsWindow.window
      var point = anchorItem.QsWindow.contentItem.mapFromItem(anchorItem, mouse.x, mouse.y)
      if (anchorWindow && iconPopup.QsWindow && anchorWindow === iconPopup.QsWindow.window)
        point = Qt.point(point.x, flyoutMenuAnchor.y + Style.gapsOut)
      item.display(anchorWindow, point.x, point.y)
      root.dismissIconPopup()
      return
    }

    // Reset before switching items: trayMenuOpener.menu binds to
    // activeTrayItem.menu, so assigning a new item invalidates the old root's
    // children immediately, before any nested opener referencing them would
    // otherwise get torn down.
    resetTrayMenu()
    activeTrayItem = item
    activeTrayAnchor = anchorItem
    trayMenuOpen = true
  }

  function trayIconSource(icon) {
    // Quickshell already resolves the tray icon into a ready-to-use image://
    // URL, including a "?path=" fallback search dir for apps that ship their
    // tray icon outside a standard theme (e.g. Steam's flat public/ dir). Hand
    // it straight to IconImage; guessing a theme sub-directory here only broke
    // apps whose layout didn't match the guess.
    return String(icon || "")
  }

  // Symbolic icons ship a fixed fill (light or dark) that the host is meant
  // to recolor to its foreground; detect them by the freedesktop "-symbolic"
  // name suffix so they can be tinted instead of rendered as-is.
  function iconIsSymbolic(icon) {
    var name = String(icon || "").split("?")[0]
    return name.slice(-9) === "-symbolic"
  }

  function trayTooltip(item) {
    return item.tooltipTitle || item.title || item.id || ""
  }

  function classifyItem(item) {
    var iid = String(item.id || "")
    if (hiddenIds.indexOf(iid) !== -1) return "hidden"
    if (pinnedIds.indexOf(iid) !== -1) return "pinned"
    return "drawer"
  }

  function ownedByOmarchy(item) {
    var layout = root.bar && root.bar.layoutConfig ? root.bar.layoutConfig : null
    return TrayModel.ownedByOmarchy(item, layout)
  }

  function bucket(category) {
    var values = SystemTray.items.values
    var result = []
    for (var i = 0; i < values.length; i++) {
      var item = values[i]
      if (item.status === Status.Passive) continue
      if (ownedByOmarchy(item)) continue
      if (category === "all") {
        result.push(item)
        continue
      }
      if (classifyItem(item) === category) result.push(item)
    }
    return result
  }

  function persistTrayState(pinned, hidden) {
    if (!root.bar || !root.bar.shell || typeof root.bar.shell.updateEntryInline !== "function") return
    var id = root.moduleName || "omarchy.tray"
    root.bar.shell.updateEntryInline(id, { id: id, pinned: pinned, hidden: hidden })
  }

  function togglePin(iid) {
    var p = pinnedIds.slice(), h = hiddenIds.slice()
    var idx = p.indexOf(iid)
    if (idx !== -1) p.splice(idx, 1)
    else {
      p.push(iid)
      var hi = h.indexOf(iid)
      if (hi !== -1) h.splice(hi, 1)
    }
    persistTrayState(p, h)
  }

  function toggleHide(iid) {
    var p = pinnedIds.slice(), h = hiddenIds.slice()
    var idx = h.indexOf(iid)
    if (idx !== -1) h.splice(idx, 1)
    else {
      h.push(iid)
      var pi = p.indexOf(iid)
      if (pi !== -1) p.splice(pi, 1)
    }
    persistTrayState(p, h)
  }

  visible: pinnedItems.length > 0 || hasDrawer
  clip: false
  implicitWidth: root.vertical ? root.barSize : trayContent.implicitWidth
  implicitHeight: root.vertical ? trayContent.implicitHeight : root.barSize

  Timer {
    id: popupCloseTimer
    interval: 160
    onTriggered: {
      if (!root.popupHovered && !root.popupHoldOpen) root.iconPopupOpen = false
    }
  }

  function onChevronHover(hovered) {
    expanded = hovered
    if (hovered) {
      if (root.managePopupOpen) return
      if (!root.hoverSuppressed) {
        popupCloseTimer.stop()
        root.iconPopupOpen = true
      }
    } else {
      root.hoverSuppressed = false
      if (!root.popupHovered) {
        if (root.popupHoldOpen) popupCloseTimer.stop()
        else popupCloseTimer.restart()
      }
    }
  }

  function handleChevronPress(button) {
    if (button === Qt.RightButton) {
      root.iconPopupOpen = false
      root.managePopupOpen = !root.managePopupOpen
    } else if (button === Qt.LeftButton) {
      if (root.iconPopupOpen) {
        popupCloseTimer.stop()
        root.iconPopupOpen = false
        root.hoverSuppressed = true
      } else {
        popupCloseTimer.stop()
        root.managePopupOpen = false
        root.iconPopupOpen = true
      }
    }
  }

  function onPopupHoverChanged(hovered) {
    root.popupHovered = hovered
    if (hovered) {
      popupCloseTimer.stop()
    } else if (!root.expanded && !root.popupHoldOpen) {
      popupCloseTimer.restart()
    }
  }

  function dismissIconPopup() {
    popupCloseTimer.stop()
    root.iconPopupOpen = false
  }

  onPopupHoldOpenChanged: {
    if (popupHoldOpen) popupCloseTimer.stop()
    else if (!popupHovered && !expanded) popupCloseTimer.restart()
  }

  Loader {
    id: trayContent
    anchors.fill: parent
    sourceComponent: root.vertical ? verticalTray : horizontalTray
  }

  Component {
    id: horizontalTray

    Item {
      id: horizontalTrayRoot

      readonly property int chevronWidth: root.hasDrawer ? expandIcon.implicitWidth : 0

      implicitWidth: pinnedRow.implicitWidth + chevronWidth
      implicitHeight: root.barSize

      Component.onCompleted: root.chevronItem = expandIcon
      Component.onDestruction: if (root && root.chevronItem === expandIcon) root.chevronItem = null

      BarIconButton {
        id: expandIcon
        bar: root.bar
        width: implicitWidth
        height: implicitHeight
        x: root.fixedAtStart ? pinnedRow.implicitWidth : 0
        text: root.chevronGlyph
        visible: root.hasDrawer
        onPressed: function(button) { root.handleChevronPress(button) }

        HoverHandler {
          onHoveredChanged: root.onChevronHover(hovered)
        }
      }

      Row {
        id: pinnedRow
        x: root.fixedAtStart ? 0 : expandIcon.width
        anchors.verticalCenter: parent.verticalCenter
        spacing: root.trayItemGap
        leftPadding: !root.fixedAtStart && root.pinnedItems.length > 0 && root.allItems.length > 0 ? root.trayJoinGap : 0
        rightPadding: root.fixedAtStart && root.pinnedItems.length > 0 && root.allItems.length > 0 ? root.trayJoinGap : 0
        Repeater {
          model: root.pinnedItems
          TrayItem {}
        }
      }
    }
  }

  Component {
    id: verticalTray

    Item {
      id: verticalTrayRoot

      readonly property int chevronHeight: root.hasDrawer ? expandIcon.implicitHeight : 0

      implicitWidth: root.barSize
      implicitHeight: pinnedCol.implicitHeight + chevronHeight

      Component.onCompleted: root.chevronItem = expandIcon
      Component.onDestruction: if (root && root.chevronItem === expandIcon) root.chevronItem = null

      BarIconButton {
        id: expandIcon
        bar: root.bar
        width: implicitWidth
        height: implicitHeight
        y: root.fixedAtStart ? pinnedCol.implicitHeight : 0
        text: root.chevronGlyph
        visible: root.hasDrawer
        onPressed: function(button) { root.handleChevronPress(button) }

        HoverHandler {
          onHoveredChanged: root.onChevronHover(hovered)
        }
      }

      Column {
        id: pinnedCol
        y: root.fixedAtStart ? 0 : expandIcon.height
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: root.trayItemGap
        topPadding: !root.fixedAtStart && root.pinnedItems.length > 0 && root.allItems.length > 0 ? root.trayJoinGap : 0
        bottomPadding: root.fixedAtStart && root.pinnedItems.length > 0 && root.allItems.length > 0 ? root.trayJoinGap : 0
        Repeater {
          model: root.pinnedItems
          TrayItem {}
        }
      }
    }
  }

  // The flyout is a full-screen layer window, clear everywhere but the card.
  // It spans its screen rather than shrink-wrapping the card because the tray
  // section's widgets it hosts are ordinary bar widgets: a widget's panel
  // places itself in its anchor window's coordinates, which line up with the
  // screen's only when the window starts at the screen's corner and spans it,
  // as the bar's own window does. It is hover-driven, with no focus grab, so
  // it never takes a click meant for a tray menu.
  PanelWindow {
    id: iconPopup

    readonly property var barWindow: root.QsWindow ? root.QsWindow.window : null
    readonly property var popupScreen: barWindow && barWindow.screen
      ? barWindow.screen : (root.bar && root.bar.screen ? root.bar.screen : null)
    readonly property string barPosition: root.bar ? root.bar.position : "top"
    readonly property real screenWidth: popupScreen ? popupScreen.width : 0
    readonly property real screenHeight: popupScreen ? popupScreen.height : 0
    readonly property int padding: Style.space(8)
    readonly property int gap: Style.gapsOut
    // Thickness of the painted bar strip, notch floor included.
    readonly property real barThickness: popupScreen && root.bar && typeof root.bar.barSizeFor === "function"
      ? root.bar.barSizeFor(popupScreen.name) : root.barSize

    readonly property int columns: Math.max(1, Math.min(root.drawerCount, root.vertical ? 1 : 5))
    readonly property real gridWidth: root.drawerCount > 0
      ? columns * root.popupItemExtent + Math.max(0, columns - 1) * root.popupGridSpacing
      : 0
    readonly property real bodyWidth: Math.max(gridWidth,
      popupSection.visible ? popupSection.implicitWidth : 0)
    readonly property real availableWidth: Math.max(Style.space(120),
      screenWidth - (root.vertical ? barThickness : 0) - gap * 2)
    readonly property real availableHeight: Math.max(Style.space(120),
      screenHeight - (root.vertical ? barThickness : 0) - gap * 2)
    readonly property real cardWidth: Math.max(Style.space(1), Math.min(bodyWidth, availableWidth))
      + card.contentLeftInset + card.contentRightInset
    readonly property real cardHeight: Math.max(Style.space(1), Math.min(iconPopupBody.implicitHeight, availableHeight))
      + card.contentTopInset + card.contentBottomInset

    // A point inside a bar item, in the screen's coordinates. The bar window
    // starts at the screen's corner for a top or left bar, and at its far
    // corner for a bottom or right one, so its window origin is added back.
    function screenPoint(item, x, y) {
      if (!item || !barWindow) return Qt.point(0, 0)
      var point = item.mapToItem(barWindow.contentItem, x, y)
      var offsetX = barPosition === "right" ? Math.max(0, screenWidth - barWindow.width) : 0
      var offsetY = barPosition === "bottom" ? Math.max(0, screenHeight - barWindow.height) : 0
      return Qt.point(point.x + offsetX, point.y + offsetY)
    }

    // Where the card hangs: under the chevron for a horizontal bar, beside it
    // for a vertical one, kept on screen.
    readonly property point cardOrigin: {
      var item = root.chevronItem
      var width = iconPopup.cardWidth
      var height = iconPopup.cardHeight
      var point = iconPopup.screenPoint(item, item ? item.width / 2 : 0, item ? item.height / 2 : 0)
      var x = point.x - width / 2
      var y = iconPopup.barThickness + iconPopup.gap
      if (iconPopup.barPosition === "bottom") {
        y = iconPopup.screenHeight - iconPopup.barThickness - iconPopup.gap - height
      } else if (iconPopup.barPosition === "left") {
        x = iconPopup.barThickness + iconPopup.gap
        y = point.y - height / 2
      } else if (iconPopup.barPosition === "right") {
        x = iconPopup.screenWidth - iconPopup.barThickness - iconPopup.gap - width
        y = point.y - height / 2
      }
      x = Math.max(iconPopup.gap, Math.min(x, iconPopup.screenWidth - width - iconPopup.gap))
      y = Math.max(iconPopup.gap, Math.min(y, iconPopup.screenHeight - height - iconPopup.gap))
      return Qt.point(Math.round(x), Math.round(y))
    }

    // Distance from the screen edge the bar sits on to the flyout card's far
    // edge. Panels opened from the widgets hosted in the flyout are placed
    // this far from that edge, so they open below the card instead of on top
    // of it.
    readonly property real flyoutFarEdge: {
      if (barPosition === "bottom") return screenHeight - card.y
      if (barPosition === "left") return card.x + card.width
      if (barPosition === "right") return screenWidth - card.x
      return card.y + card.height
    }

    screen: popupScreen
    visible: root.iconPopupOpen || card.shown > 0
    color: "transparent"
    anchors { top: true; left: true; right: true; bottom: true }
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    // Only the card takes input; the rest of the screen keeps its clicks.
    mask: Region { item: root.iconPopupOpen ? card : null }

    BorderSurface {
      id: card
      x: iconPopup.cardOrigin.x
      y: iconPopup.cardOrigin.y
      width: iconPopup.cardWidth
      height: iconPopup.cardHeight
      color: Commons.Color.popups.background
      borderSpec: Border.localOrSurfaceSpec("popups", "border",
        Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.45),
        Commons.Color.popups.border, Math.max(1, Style.space(2)))
      padding: iconPopup.padding
      radius: Style.cornerRadius

      // Grows out of the bar from just under full size as it fades in, as the
      // bar's own popups do, and goes in two thirds of the time.
      property real shown: root.iconPopupOpen ? 1 : 0
      Behavior on shown {
        id: showing
        NumberAnimation {
          duration: Style.duration(showing.targetValue > 0 ? 180 : 120)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }
      opacity: shown
      scale: 0.97 + 0.03 * shown
      transformOrigin: iconPopup.barPosition === "bottom" ? Item.Bottom
        : iconPopup.barPosition === "left" ? Item.Left
        : iconPopup.barPosition === "right" ? Item.Right : Item.Top

      Item {
        id: iconPopupContent
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        clip: true
        LayoutMirroring.enabled: Commons.I18n.rightToLeft
        LayoutMirroring.childrenInherit: true

        Column {
          id: iconPopupBody
          width: parent.width
          spacing: Style.space(6)

          Flow {
            id: drawerGrid
            visible: root.drawerCount > 0
            width: Math.min(iconPopup.gridWidth, iconPopup.availableWidth)
            x: Math.round((iconPopupBody.width - width) / 2)
            spacing: root.popupGridSpacing

            Repeater {
              model: root.drawerItems
              delegate: TrayItem { popupMode: true }
            }
          }

          // The tray section's widgets, drawn by the bar into sectionHost.
          SectionArea {
            id: popupSection
            visible: root.sectionCount > 0
            x: Math.round((iconPopupBody.width - width) / 2)
          }
        }
      }

      HoverHandler {
        id: cardHover
        onHoveredChanged: root.onPopupHoverChanged(hovered)
      }
    }

    // Where a menu opened from a hosted icon hangs: the card's bottom edge
    // under that icon, so the menu opens below the flyout rather than over
    // its lower row.
    Item {
      id: flyoutMenuAnchor
      visible: false
      width: 0
      height: 0
      x: {
        var icon = root.activeTrayAnchor
        if (icon && icon.QsWindow && iconPopup.QsWindow
            && icon.QsWindow.window === iconPopup.QsWindow.window && icon.width > 0)
          return Math.round(icon.mapToItem(iconPopup.contentItem, icon.width / 2, 0).x)
        return Math.round(card.x + card.width / 2)
      }
      y: Math.round(card.y + card.height)
    }
  }

  PopupCard {
    id: managePopup
    anchorItem: root
    owner: root
    bar: root.bar
    open: root.managePopupOpen
    onVisibleChanged: if (!visible) manageFlick.contentY = 0
    contentWidth: managePopup.fittedContentWidth(Style.space(300))
    contentHeight: managePopup.fittedContentHeight(
      manageHeader.implicitHeight + (root.allItems.length > 0 ? manageColumn.spacing + manageListColumn.implicitHeight : 0),
      Style.space(420)
    )

    Column {
      id: manageColumn
      anchors.fill: parent
      spacing: Style.space(8)

      Column {
        id: manageHeader
        width: parent.width
        spacing: Style.space(8)

        Text {
          text: Commons.I18n.t("tray.title")
          textFormat: Text.PlainText
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: true
        }

        Text {
          text: Commons.I18n.t("tray.help")
          textFormat: Text.PlainText
          color: Qt.darker(root.foreground, 1.4)
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
          width: parent.width
        }

        Text {
          visible: root.allItems.length === 0
          text: Commons.I18n.t("tray.empty")
          textFormat: Text.PlainText
          color: Qt.darker(root.foreground, 1.5)
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.italic: true
        }
      }

      Flickable {
        id: manageFlick
        visible: root.allItems.length > 0
        width: manageColumn.width
        height: Math.max(0, manageColumn.height - manageHeader.height - manageColumn.spacing)
        contentWidth: width
        contentHeight: manageListColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height

        ScrollBar.vertical: ScrollBar {
          id: manageScrollBar
          policy: ScrollBar.AsNeeded
        }

        WheelScroll {
          flickable: manageFlick
          stepHeight: 28 + manageListColumn.spacing
        }

        Column {
          id: manageListColumn
          width: manageFlick.width - (manageFlick.interactive ? manageScrollBar.width + Style.space(4) : 0)
          spacing: Style.space(8)

          Repeater {
            model: root.allItems
            delegate: Item {
              id: rowRoot
              required property var modelData
              required property int index
              width: manageListColumn.width
              implicitHeight: 28

              readonly property string itemId: String(modelData.id || "")
              readonly property string displayName: {
                var t = String(modelData.title || "").trim()
                if (t) return t
                var tt = String(modelData.tooltipTitle || "").trim()
                if (tt) return tt
                var id = String(modelData.id || "")
                var slash = id.lastIndexOf("/")
                return slash !== -1 ? id.substring(slash + 1) : (id || Commons.I18n.t("tray.unknown"))
              }
              readonly property bool isPinned: root.pinnedIds.indexOf(itemId) !== -1
              readonly property bool isHidden: root.hiddenIds.indexOf(itemId) !== -1

              TrayIcon {
                id: rowIcon
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                width: 16
                height: 16
                icon: rowRoot.modelData.icon
              }

              Text {
                textFormat: Text.PlainText
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: rowIcon.right
                anchors.leftMargin: Style.space(10)
                anchors.right: rowHideBtn.left
                anchors.rightMargin: Style.space(8)
                text: rowRoot.displayName
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideRight
              }

              Button {
                id: rowPinBtn
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: parent.right
                iconText: "\uf08d"
                text: rowRoot.isPinned ? Commons.I18n.t("tray.unpin") : Commons.I18n.t("tray.pin")
                foreground: root.foreground
                horizontalPadding: 8
                verticalPadding: 3
                iconSize: Style.font.bodySmall
                fontSize: Style.font.bodySmall
                onClicked: root.togglePin(rowRoot.itemId)
              }

              Button {
                id: rowHideBtn
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: rowPinBtn.left
                anchors.rightMargin: Style.space(6)
                iconText: "\uf06e"
                text: rowRoot.isHidden ? Commons.I18n.t("tray.show") : Commons.I18n.t("tray.hide")
                foreground: root.foreground
                horizontalPadding: 8
                verticalPadding: 3
                iconSize: Style.font.bodySmall
                fontSize: Style.font.bodySmall
                onClicked: root.toggleHide(rowRoot.itemId)
              }
            }
          }
        }
      }
    }
  }

  QsMenuOpener {
    id: trayMenuOpener
    menu: root.activeTrayItem ? root.activeTrayItem.menu : null
  }

  PopupCard {
    id: trayMenuPopup
    // A menu for an icon in the flyout hangs from the card's bottom edge; a
    // menu for a pinned icon on the bar hangs from that icon.
    anchorItem: {
      var icon = root.activeTrayAnchor
      var win = icon && icon.QsWindow ? icon.QsWindow.window : null
      if (win && iconPopup.QsWindow && win === iconPopup.QsWindow.window)
        return flyoutMenuAnchor
      return icon || root
    }
    owner: root
    bar: root.bar
    open: root.trayMenuOpen
    // The card fades out over 140ms (visible stays true for that whole time --
    // see PopupCard's own visible: open || card.opacity > 0), so resetting on
    // "open" would swap a live submenu for the root menu mid-fade: a visible
    // flash, and a resize/reposition if the two have different geometry. Wait
    // for the fade to actually finish. Switching to a different tray item
    // still resets immediately, from openTrayMenu() itself.
    onVisibleChanged: if (!visible) root.resetTrayMenu()
    padding: Style.space(8)
    borderColor: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.45)
    contentWidth: trayMenuPopup.fittedContentWidth(Style.space(232))
    contentHeight: trayMenuPopup.fittedContentHeight(menuHeaderHeight + trayMenuColumn.implicitHeight, Style.space(420))

    // Column skips invisible children but keeps reporting their height, so
    // read the header's extent through its own visibility.
    readonly property int menuHeaderHeight: menuHeader.visible ? menuHeader.implicitHeight : 0

    Column {
      id: trayMenuLayout
      anchors.fill: parent
      spacing: 0

      // Header for a drilled-into submenu: names where we are and walks back
      // out. Pinned above the Flickable rather than scrolling with the rows,
      // so the way back stays reachable in a submenu taller than the card.
      // Only present below the root level, so the root menu is unchanged.
      Column {
        id: menuHeader
        visible: root.submenuDepth > 0
        width: trayMenuLayout.width
        spacing: 0

        Item {
          id: menuBackRow
          width: menuHeader.width
          implicitHeight: Style.space(30)

          Rectangle {
            anchors.fill: parent
            radius: Math.max(2, Style.cornerRadius)
            color: backMouse.containsMouse ? Style.hoverFillFor(root.foreground, root.foreground) : "transparent"
          }

          Text {
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            width: Style.space(22)
            horizontalAlignment: Text.AlignHCenter
            textFormat: Text.PlainText
            // Back points against the reading direction.
            text: Commons.I18n.rightToLeft ? "\u203a" : "\u2039"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            textFormat: Text.PlainText
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            anchors.leftMargin: Style.space(28)
            anchors.right: parent.right
            anchors.rightMargin: Style.space(10)
            text: root.currentTitle
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
          }

          MouseArea {
            id: backMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              if (root.menuLevelSettling) return
              // Reset before the model swap so the parent level shows from
              // the top (same ordering as the row delegate below).
              trayMenuFlick.contentY = 0
              root.leaveSubmenu()
            }
          }
        }

        Item {
          width: menuHeader.width
          implicitHeight: Style.space(11)

          Rectangle {
            anchors.left: parent.left
            anchors.leftMargin: Style.space(10)
            anchors.right: parent.right
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            height: 1
            color: Commons.Color.popups.border
            opacity: 0.45
          }
        }
      }

      Flickable {
        id: trayMenuFlick
        width: trayMenuLayout.width
        height: trayMenuLayout.height - trayMenuPopup.menuHeaderHeight
        contentWidth: width
        contentHeight: trayMenuColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height

        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        WheelScroll {
          flickable: trayMenuFlick
          stepHeight: Style.space(30)
        }

        Column {
          id: trayMenuColumn
          width: trayMenuFlick.width
          spacing: 0

          Repeater {
            model: root.currentChildren

            delegate: Item {
              id: menuRow
              required property var modelData
              required property int index

              readonly property string rowText: String(modelData.text || "")
              readonly property string activeTitle: root.activeTrayItem ? String(root.activeTrayItem.title || root.activeTrayItem.id || "") : ""
              // Both only ever describe the root menu; inside a submenu the first
              // rows are real entries and must not be swallowed.
              readonly property bool atRoot: root.submenuDepth === 0
              readonly property bool rootTitleEntry: atRoot && index === 0 && modelData.hasChildren && rowText.toLowerCase() === activeTitle.toLowerCase()
              readonly property bool leadingSeparator: atRoot && modelData.isSeparator && index <= 1
              readonly property bool hiddenRow: rootTitleEntry || leadingSeparator

              visible: !hiddenRow
              width: trayMenuColumn.width
              implicitHeight: hiddenRow ? 0 : (modelData.isSeparator ? Style.space(11) : Style.space(30))
              opacity: modelData.enabled ? 1.0 : 0.45

              Rectangle {
                visible: menuRow.modelData.isSeparator
                anchors.left: parent.left
                anchors.leftMargin: Style.space(10)
                anchors.right: parent.right
                anchors.rightMargin: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                height: 1
                color: Commons.Color.popups.border
                opacity: 0.45
              }

              Rectangle {
                visible: !menuRow.modelData.isSeparator
                anchors.fill: parent
                radius: Math.max(2, Style.cornerRadius)
                color: rowMouse.containsMouse && menuRow.modelData.enabled ? Style.hoverFillFor(root.foreground, root.foreground) : "transparent"
              }

              Text {
                textFormat: Text.PlainText
                visible: !menuRow.modelData.isSeparator && menuRow.modelData.buttonType !== QsMenuButtonType.None
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                width: Style.space(22)
                horizontalAlignment: Text.AlignHCenter
                text: menuRow.modelData.checkState === Qt.Checked ? "\uf00c" : ""
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              Image {
                id: menuIcon
                visible: !menuRow.modelData.isSeparator && String(menuRow.modelData.icon || "") !== ""
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.leftMargin: Style.space(24)
                width: Style.space(16)
                height: Style.space(16)
                fillMode: Image.PreserveAspectFit
                // Decode at physical pixels: IconImage uses the logical size,
                // which leaves PNG icons upscaled and blurry on HiDPI displays.
                sourceSize.width: width * Screen.devicePixelRatio
                sourceSize.height: height * Screen.devicePixelRatio
                source: menuRow.modelData.icon
              }

              Text {
                textFormat: Text.PlainText
                visible: !menuRow.modelData.isSeparator
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.leftMargin: menuIcon.visible ? Style.space(46) : Style.space(28)
                anchors.right: submenuGlyph.left
                anchors.rightMargin: Style.space(8)
                text: menuRow.rowText
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideRight
              }

              Text {
                id: submenuGlyph
                visible: !menuRow.modelData.isSeparator && menuRow.modelData.hasChildren
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: parent.right
                anchors.rightMargin: Style.space(10)
                textFormat: Text.PlainText
                text: Commons.I18n.rightToLeft ? "\u2039" : "\u203a"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: !menuRow.modelData.isSeparator && menuRow.modelData.enabled
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: {
                  if (root.menuLevelSettling) return
                  if (menuRow.modelData.hasChildren) {
                    // Reset scroll BEFORE swapping the model: the swap destroys
                    // this delegate synchronously and ids stop resolving after.
                    trayMenuFlick.contentY = 0
                    root.enterSubmenu(menuRow.modelData, menuRow.rowText)
                  } else {
                    menuRow.modelData.triggered()
                    root.close()
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  // Renders a tray icon, recoloring symbolic icons to the bar foreground so
  // they stay visible on any theme (a raw symbolic icon keeps its baked-in
  // fill and disappears against a matching background).
  component TrayIcon: Item {
    id: trayIconRoot
    required property var icon
    readonly property bool symbolic: root.iconIsSymbolic(icon)

    Image {
      id: trayIconImage
      anchors.fill: parent
      fillMode: Image.PreserveAspectFit
      // Decode at physical pixels: IconImage uses the logical size,
      // which leaves PNG icons upscaled and blurry on HiDPI displays.
      sourceSize.width: Math.round(Math.min(width, height) * Screen.devicePixelRatio)
      sourceSize.height: Math.round(Math.min(width, height) * Screen.devicePixelRatio)
      source: root.trayIconSource(trayIconRoot.icon)
      // Kept as a hidden layer so the effect can sample it as a texture.
      visible: !trayIconRoot.symbolic
      layer.enabled: trayIconRoot.symbolic
    }

    // Paint the foreground through the icon's alpha. MultiEffect's colorization
    // keeps the source's lightness, so a dark fill stayed dark on a dark bar.
    Rectangle {
      anchors.fill: trayIconImage
      color: root.foreground
      visible: trayIconRoot.symbolic
      layer.enabled: trayIconRoot.symbolic
      layer.effect: MultiEffect {
        maskEnabled: true
        maskSource: trayIconImage
        maskThresholdMin: 0.5
        maskSpreadAtMin: 1.0
      }
    }
  }

  // What the widgets hosted in the flyout see as `bar`. Everything forwards
  // to the real bar object they were given; only `barSizeFor` differs: it
  // answers with the flyout's far edge instead of the bar's thickness, so the
  // panels those widgets open hang below the flyout card rather than over it.
  // `barSize` itself stays the real thickness so the widgets draw at their
  // normal bar size.
  component FlyoutBar: QtObject {
    id: flyoutBar

    property var target: null
    readonly property bool isFlyoutBar: true

    readonly property bool vertical: target ? target.vertical === true : false
    readonly property string position: target ? String(target.position || "top") : "top"
    readonly property int barSize: target ? Number(target.barSize) || 0 : 0
    readonly property color foreground: target && target.foreground !== undefined
      ? target.foreground : "transparent"
    readonly property color barForeground: target && target.barForeground !== undefined
      ? target.barForeground : "transparent"
    readonly property color background: target && target.background !== undefined
      ? target.background : "transparent"
    readonly property color urgent: target && target.urgent !== undefined
      ? target.urgent : "transparent"
    readonly property string fontFamily: target && target.fontFamily !== undefined
      ? target.fontFamily : ""
    readonly property bool barHidden: target ? target.barHidden === true : false
    readonly property bool sessionLocked: target ? target.sessionLocked === true : false
    readonly property bool transparent: target ? target.transparent === true : false
    readonly property bool foregroundAnimationEnabled: target
      ? target.foregroundAnimationEnabled !== false : true
    readonly property bool traySectionDragActive: target
      ? target.traySectionDragActive === true : false
    readonly property bool traySectionPopoutOpen: target
      ? target.traySectionPopoutOpen === true : false
    readonly property var activePopout: target ? target.activePopout : null
    readonly property var clickTargets: target && target.clickTargets
      ? target.clickTargets : []
    readonly property var layoutConfig: target && target.layoutConfig
      ? target.layoutConfig : ({})
    readonly property var foreignPopoutMarker: target && target.foreignPopoutMarker
      ? target.foreignPopoutMarker : ({ foreign: true })
    readonly property var shell: target ? target.shell : null
    readonly property var layout: target ? target.layout : null
    readonly property var iconSize: target ? target.iconSize : undefined
    readonly property var iconSlot: target ? target.iconSlot : undefined
    readonly property var iconFont: target ? target.iconFont : undefined
    readonly property var iconCanvas: target ? target.iconCanvas : undefined
    readonly property var statusSlot: target ? target.statusSlot : undefined
    readonly property var pendingUpdates: target ? target.pendingUpdates : undefined
    readonly property var screen: target ? target.screen : null
    readonly property bool active: target ? target.active === true : false
    readonly property real sizeHorizontal: target ? Number(target.sizeHorizontal) || 0 : 0
    readonly property real sizeVertical: target ? Number(target.sizeVertical) || 0 : 0
    readonly property bool microphoneMuted: target ? target.microphoneMuted === true : false
    readonly property bool microphoneLive: target ? target.microphoneLive === true : false
    readonly property bool microphoneInUse: target ? target.microphoneInUse === true : false
    readonly property bool dayLight: target ? target.dayLight === true : false
    readonly property bool nightLight: target ? target.nightLight === true : false
    readonly property bool stayAwake: target ? target.stayAwake === true : false
    readonly property bool allowIdleLock: target ? target.allowIdleLock !== false : true
    readonly property bool allowNotifications: target ? target.allowNotifications !== false : true
    readonly property bool disablePasswordlessLogin: target
      ? target.disablePasswordlessLogin === true : false
    readonly property bool disablePasswordlessSudo: target
      ? target.disablePasswordlessSudo === true : false
    readonly property bool remoteSession: target ? target.remoteSession === true : false
    readonly property bool screenRecording: target ? target.screenRecording === true : false
    readonly property bool silenced: target ? target.silenced === true : false
    readonly property bool silencedUnread: target ? target.silencedUnread === true : false
    readonly property bool unread: target ? target.unread === true : false
    readonly property bool isBarWidgetOpen: target ? target.isBarWidgetOpen === true : false
    readonly property bool centerHoverRevealSuppressed: target
      ? target.centerHoverRevealSuppressed === true : false
    readonly property var idle: target ? target.idle : null
    readonly property var notchHeight: target ? target.notchHeight : undefined
    readonly property var remoteSessionFrom: target ? target.remoteSessionFrom : null
    readonly property var passwordlessSudoDisableFailed: target
      ? target.passwordlessSudoDisableFailed : false
    readonly property var passwordlessSudoDisableFailedBody: target
      ? target.passwordlessSudoDisableFailedBody : ""

    function callTarget(name, args) {
      var owner = target
      if (!owner) return undefined
      var fn = owner[name]
      if (typeof fn !== "function") return undefined
      return fn.apply(owner, args)
    }

    function barSizeFor(screenName) {
      return iconPopup ? iconPopup.flyoutFarEdge : (target ? target.barSize : 0)
    }
    function showTooltip(item, text) { return callTarget("showTooltip", [item, text]) }
    function hideTooltip(item) { return callTarget("hideTooltip", [item]) }
    function registerClickTarget(item) { return callTarget("registerClickTarget", [item]) }
    function unregisterClickTarget(item) { return callTarget("unregisterClickTarget", [item]) }
    function requestPopout(owner) { return callTarget("requestPopout", [owner]) }
    function releasePopout(owner) { return callTarget("releasePopout", [owner]) }
    function notePopoutCard(card) { return callTarget("notePopoutCard", [card]) }
    function popoutCardFor(owner) { return callTarget("popoutCardFor", [owner]) }
    function switchPanelFrom(owner, direction) { return callTarget("switchPanelFrom", [owner, direction]) }
    function targetBelongsToWindow(item, window) { return callTarget("targetBelongsToWindow", [item, window]) }
    function moduleWidgets(id) { return callTarget("moduleWidgets", [id]) }
    function run(command) { return callTarget("run", [command]) }
    function setCenterHoverRevealSuppressed(value) { return callTarget("setCenterHoverRevealSuppressed", [value]) }
    function hideBarWidget(id) { return callTarget("hideBarWidget", [id]) }
    function summonBarWidget(id) { return callTarget("summonBarWidget", [id]) }
    function stopRecording() { return callTarget("stopRecording", []) }
  }

  Component {
    id: flyoutBarComponent
    FlyoutBar {}
  }

  // The tray section's place in the drawer: the bar parents its widgets here.
  // Empty, it takes no room.
  component SectionArea: Item {
    id: sectionArea
    implicitWidth: childrenRect.width
    implicitHeight: childrenRect.height

    // Swaps each hosted widget's bar for a FlyoutBar shim. The bar re-injects
    // its own object when the widget moves or its settings change, so this
    // runs again while the flyout is shown.
    function wrapBarsIn(item) {
      if (!item) return
      if (item && "bar" in item && item.bar && item.bar.isFlyoutBar !== true
          && item.bar.barSize !== undefined && item.bar.position !== undefined) {
        var original = item.bar
        var shim = flyoutBarComponent.createObject(sectionArea, { target: original })
        if (shim) item.bar = shim
      }
      var kids = item.children
      if (kids) for (var i = 0; i < kids.length; i++) wrapBarsIn(kids[i])
    }

    onVisibleChanged: if (visible) Qt.callLater(wrapBarsIn, sectionArea)
    onChildrenChanged: Qt.callLater(wrapBarsIn, sectionArea)

    Timer {
      interval: 150
      repeat: true
      running: sectionArea.visible
      onTriggered: sectionArea.wrapBarsIn(sectionArea)
    }

    Component.onCompleted: root.sectionHost = sectionArea
    // The bar can tear this area down after the widget itself is gone
    // (a plugin rescan destroys them in its own order), so unregister
    // only while the widget is still there to unregister from.
    Component.onDestruction: if (root && root.sectionHost === sectionArea) root.sectionHost = null
  }

  component TrayItem: Item {
    id: trayItemRoot

    required property var modelData
    property bool popupMode: false
    readonly property real itemExtent: popupMode ? root.popupItemExtent : root.trayItemExtent
    readonly property real itemIconSize: popupMode ? root.popupIconExtent : Style.bar.iconSize

    visible: modelData.status !== Status.Passive
    implicitWidth: visible ? itemExtent : 0
    implicitHeight: visible ? itemExtent : 0

    function displayMenu(mouse) {
      root.openTrayMenu(trayItemRoot.modelData, trayItemRoot, mouse)
    }

    Rectangle {
      visible: trayItemRoot.popupMode && mouseArea.containsMouse
      anchors.fill: parent
      anchors.margins: Style.space(2)
      radius: Math.max(2, Style.cornerRadius)
      color: Style.hoverFillFor(root.foreground, root.foreground)
    }

    TrayIcon {
      x: Math.round((parent.width - width) / 2)
      y: Math.round((parent.height - height) / 2)
      width: trayItemRoot.itemIconSize
      height: trayItemRoot.itemIconSize
      icon: trayItemRoot.modelData.icon
    }

    MouseArea {
      id: mouseArea
      anchors.fill: parent
      acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: if (root.bar) root.bar.showTooltip(trayItemRoot, root.trayTooltip(modelData))
      onExited: if (root.bar) root.bar.hideTooltip(trayItemRoot)
      onPressed: function(mouse) {
        if (mouse.button === Qt.RightButton) {
          trayItemRoot.displayMenu(mouse)
          mouse.accepted = true
        }
      }
      onClicked: function(mouse) {
        if (mouse.button === Qt.RightButton) {
          mouse.accepted = true
        } else if (mouse.button === Qt.MiddleButton) {
          trayItemRoot.modelData.secondaryActivate()
          if (trayItemRoot.popupMode) root.dismissIconPopup()
        } else if (trayItemRoot.modelData.onlyMenu) {
          trayItemRoot.displayMenu(mouse)
        } else {
          trayItemRoot.modelData.activate()
          if (trayItemRoot.popupMode) root.dismissIconPopup()
        }
      }
      // A double-click's second click lands here, not in onClicked.
      onDoubleClicked: function(mouse) {
        if (mouse.button === Qt.LeftButton && TrayModel.activatesOnDoubleClick(trayItemRoot.modelData))
          trayItemRoot.modelData.activate()
      }
      onWheel: function(wheel) {
        trayItemRoot.modelData.scroll(wheel.angleDelta.y, false)
      }
    }

    readonly property bool tooltipHovered: visible && opacity > 0 && mouseArea.containsMouse
  }
}
