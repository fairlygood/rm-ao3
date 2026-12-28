import QtQuick
import net.asivery.AppLoad 1.0
import xofm.libs.epaper 1.0 // xochitl's e-ink refresh-mode helper (stubbed on PC)

Rectangle {
    id: root
    anchors.fill: parent
    color: "white"

    // Must match backend/main.go
    readonly property int msgBrowse: 1
    readonly property int msgSave: 2
    readonly property int msgTagSearch: 3
    readonly property int msgFolder: 4
    readonly property int msgResults: 100
    readonly property int msgSaved: 101
    readonly property int msgError: 102
    readonly property int msgTagMatches: 103
    readonly property int msgFolderSet: 104

    // browse state (mirrors the backend's state.json)
    property string tagHref: ""
    property string tagName: ""
    property string ratingId: ""
    property bool showMature: false  // off by default: listing hides Mature/Explicit works
    property bool completeOnly: false
    property string sortId: ""      // "" latest, kudos_count, word_count, hits
    property var includeTags: []
    property var excludeTags: []
    property var fandomTags: []
    property var warningIds: []
    property var kbMatches: []
    property bool kbSearching: false
    property string kbMode: ""      // "" | "include" | "exclude" | "fandom" | "folder" (on-screen keyboard)
    property string kbText: ""
    property string libraryFolder: "AO3"  // where saves go; backend sends the stored value
    property bool folderCommitted: false
    property int page: 1
    property bool hasNext: false
    property bool hasPrev: false

    property var works: []
    property bool loading: true
    property bool loadedOnce: false
    property string status: "Loading…"
    property string errorMsg: ""
    property bool showFilter: false
    property bool showDetail: false
    property var detail: null
    property string toast: ""
    property bool saving: false
    property string savedFor: ""

    function unloading() {
        backend.terminate()
    }

    function ratingLabel(id) {
        if (id === "9") return "Not Rated"
        if (id === "10") return "General"
        if (id === "11") return "Teen"
        if (id === "12") return "Mature"
        if (id === "13") return "Explicit"
        return ""
    }

    function sortLabel(id) {
        if (id === "kudos_count") return "Kudos"
        if (id === "word_count") return "Words"
        if (id === "hits") return "Hits"
        return "Latest"
    }

    function summaryLine() {
        var bits = []
        if (root.tagName !== "") bits.push(root.tagName)
        bits.push(root.sortLabel(root.sortId))
        if (root.ratingId !== "") bits.push(root.ratingLabel(root.ratingId))
        if (root.showMature) bits.push("mature allowed")
        if (root.completeOnly) bits.push("Complete only")
        if (root.fandomTags.length > 0) bits.push("fandom: " + root.fandomTags.join(", "))
        if (root.warningIds.length > 0)
            bits.push(root.warningIds.length + (root.warningIds.length === 1 ? " warning" : " warnings"))
        if (root.includeTags.length > 0) bits.push("+" + root.includeTags.join(", +"))
        if (root.excludeTags.length > 0) bits.push("−" + root.excludeTags.join(", −"))
        if (bits.length === 1)
            return "Latest works"
        return bits.join(" · ")
    }

    function hasFilters() {
        return root.ratingId !== "" || root.showMature || root.completeOnly || root.sortId !== ""
            || root.tagHref !== "" || root.includeTags.length > 0 || root.excludeTags.length > 0
            || root.fandomTags.length > 0 || root.warningIds.length > 0
    }

    function hasWarning(id) {
        return root.warningIds.indexOf(id) >= 0
    }

    function toggleWarning(id) {
        var list = root.warningIds.slice()
        var i = list.indexOf(id)
        if (i >= 0) list.splice(i, 1)
        else list.push(id)
        root.warningIds = list
    }

    function tagSearch(term) {
        if (term.length < 2) {
            root.kbMatches = []
            return
        }
        root.kbSearching = true
        backend.sendMessage(root.msgTagSearch, JSON.stringify({
            kind: root.kbMode === "fandom" ? "fandom" : "tag", term: term }))
    }

    // the include / exclude / fandom lists
    function tagList(kind) {
        if (kind === "include") return root.includeTags
        if (kind === "fandom") return root.fandomTags
        return root.excludeTags
    }

    function setTagList(kind, list) {
        if (kind === "include") root.includeTags = list
        else if (kind === "fandom") root.fandomTags = list
        else root.excludeTags = list
    }

    function addTagToList(kind, name) {
        name = (name || "").trim()
        if (name === "")
            return false
        var list = root.tagList(kind).slice()
        for (var i = 0; i < list.length; i++)
            if (list[i].toLowerCase() === name.toLowerCase())
                return false
        list.push(name)
        root.setTagList(kind, list)
        return true
    }

    function removeTag(kind, index) {
        var list = root.tagList(kind).slice()
        list.splice(index, 1)
        root.setTagList(kind, list)
    }


    function requestPage(p) {
        root.page = p
        root.loading = true
        root.errorMsg = ""
        root.status = "Loading…"
        backend.sendMessage(root.msgBrowse, JSON.stringify({
            tag_href: root.tagHref, tag_name: root.tagName, rating: root.ratingId,
            show_mature: root.showMature, complete: root.completeOnly, sort: root.sortId,
            include_tags: root.includeTags, exclude_tags: root.excludeTags,
            fandom_tags: root.fandomTags, warning_ids: root.warningIds, page: p
        }))
    }


    function saveWork(w) {
        if (root.saving)
            return
        root.saving = true
        root.savedFor = w.id
        root.toast = "Downloading and converting…"
        toastTimer.restart()
        backend.sendMessage(root.msgSave, JSON.stringify({ id: w.id, title: w.title, author: w.author }))
    }

    function openFolderEntry() {
        root.kbMode = "folder"
    }

    AppLoad {
        id: backend
        applicationID: "ao3-rm" // must match manifest.json
        onMessageReceived: (type, contents) => root.handleMessage(type, contents)
    }

    Timer {
        id: toastTimer
        interval: 4000
        repeat: false
        onTriggered: root.toast = ""
    }

    function handleMessage(type, contents) {
        try {
            if (type === root.msgResults) {
                var p = JSON.parse(contents)
                // the backend echoes the browse state it used, so a reopened app
                // (or a re-attached frontend) shows the right filters
                root.tagHref = p.tag_href || ""
                root.tagName = p.tag_name || ""
                root.ratingId = p.rating || ""
                root.showMature = p.show_mature === true
                root.completeOnly = p.complete === true
                root.sortId = p.sort || ""
                root.includeTags = p.include_tags || []
                root.excludeTags = p.exclude_tags || []
                root.fandomTags = p.fandom_tags || []
                root.warningIds = p.warning_ids || []
                root.works = p.works || []
                root.page = p.page || 1
                root.hasNext = p.has_next === true
                root.hasPrev = p.has_prev === true
                root.loading = false
                root.loadedOnce = true
                root.errorMsg = ""
                root.status = root.works.length === 0
                    ? "No works found"
                    : root.works.length + " works · page " + root.page
            } else if (type === root.msgFolderSet) {
                var f = JSON.parse(contents)
                root.libraryFolder = f.folder || "AO3"
                if (root.folderCommitted) {
                    root.folderCommitted = false
                    root.toast = "Download folder updated to: " + root.libraryFolder
                    toastTimer.restart()
                }
            } else if (type === root.msgSaved) {
                var s = JSON.parse(contents)
                root.saving = false
                if (s.ok === true) {
                    root.toast = "Saved to " + (s.folder || root.libraryFolder) + ": " + (s.title || "")
                } else {
                    root.toast = "Save failed: " + (s.error || "unknown error")
                }
                toastTimer.restart()
            } else if (type === root.msgTagMatches) {
                var m = JSON.parse(contents)
                // only adopt the matches for what is still typed in the box
                if (m.term === root.kbText.trim()) {
                    root.kbMatches = m.items || []
                    root.kbSearching = false
                }
            } else if (type === root.msgError) {
                var e = JSON.parse(contents)
                root.loading = false
                root.loadedOnce = true
                root.errorMsg = e.message || "request failed"
                root.status = root.errorMsg
            }
        } catch (err) {
            root.status = "Error handling backend message"
            console.log("handleMessage failed:", err, contents)
        }
    }

    // ---- header ----
    Item {
        id: header
        enabled: !root.showFilter && !root.showDetail
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: 150

        Column {
            anchors.left: parent.left
            anchors.leftMargin: 24
            anchors.right: filterButton.left
            anchors.rightMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            spacing: 6

            Text {
                width: parent.width
                text: "AO3 Browser"
                elide: Text.ElideRight
                font.pixelSize: 50
                font.bold: true
                color: "black"
            }
            Text {
                width: parent.width
                text: root.loading ? "Loading…" : (root.errorMsg !== "" ? root.errorMsg : root.summaryLine())
                elide: Text.ElideRight
                font.pixelSize: 28
                color: root.errorMsg !== "" ? "#8a0000" : "#555555"
            }
        }

        Rectangle {
            id: filterButton
            anchors.right: parent.right
            anchors.rightMargin: 24
            anchors.verticalCenter: parent.verticalCenter
            width: 180
            height: 86
            radius: 10
            border.width: 2
            border.color: "black"
            color: root.hasFilters() ? "black" : (filterTap.pressed ? "#dddddd" : "white")

            Text {
                anchors.centerIn: parent
                text: "Filter"
                font.pixelSize: 36
                color: root.hasFilters() ? "white" : "black"
            }
            TapHandler {
                id: filterTap
                onTapped: root.showFilter = true
            }
        }

        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: 2
            color: "black"
        }
    }

    // ---- works list ----
    // ScreenModeItem (xochitl's own QML type) picks the e-ink waveform/refresh
    // mode for the area it covers: Animation keeps scrolling responsive.
    ScreenModeItem {
        id: listMode
        anchors.top: header.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: pager.top
        // Animation while the list is moving (fast partial updates); Content once
        // it stops, which gives the area its full-quality repaint (clears ghosting)
        mode: (list.moving || list.flicking) ? ScreenModeItem.Animation : ScreenModeItem.Content

        ListView {
            id: list
            enabled: !root.showFilter && !root.showDetail
            anchors.fill: parent
            clip: true
            model: root.works
            cacheBuffer: 2000
            boundsBehavior: Flickable.StopAtBounds

        delegate: Item {
            width: list.width
            height: card.height + 30

            Column {
                id: card
                anchors.left: parent.left
                anchors.leftMargin: 24
                anchors.right: parent.right
                anchors.rightMargin: 24
                anchors.top: parent.top
                anchors.topMargin: 16
                spacing: 8

                Text {
                    width: parent.width
                    text: modelData.title || ""
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    font.pixelSize: 34
                    font.bold: true
                    color: "black"
                }

                Text {
                    width: parent.width
                    text: "by " + (modelData.author || "Anonymous")
                    elide: Text.ElideRight
                    font.pixelSize: 26
                    color: "#333333"
                }

                Text {
                    width: parent.width
                    text: (modelData.fandoms || []).map(function (f) { return f.name }).join(", ")
                    elide: Text.ElideRight
                    font.pixelSize: 26
                    font.italic: true
                    color: "#444444"
                }

                Text {
                    width: parent.width
                    text: [modelData.rating, modelData.warnings_text, modelData.category,
                           modelData.complete ? "Complete" : "In progress"].filter(function (x) { return x && x !== "" }).join(" · ")
                    elide: Text.ElideRight
                    font.pixelSize: 23
                    color: "#555555"
                }

                Text {
                    width: parent.width
                    text: root.tagsPreview(modelData)
                    elide: Text.ElideRight
                    visible: text !== ""
                    font.pixelSize: 23
                    color: "#555555"
                }

                Text {
                    width: parent.width
                    text: modelData.summary || ""
                    visible: text !== ""
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    font.pixelSize: 24
                    color: "#222222"
                }

                Text {
                    width: parent.width
                    text: root.statsLine(modelData)
                    elide: Text.ElideRight
                    font.pixelSize: 22
                    color: "#777777"
                }
            }

            TapHandler {
                onTapped: {
                    root.detail = modelData
                    detailScroll.contentY = 0
                    root.showDetail = true
                }
            }

            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 1
                color: "#bbbbbb"
            }
        }
        }
    }

    function tagsPreview(w) {
        var out = []
        var groups = [w.relationships, w.characters, w.freeforms]
        for (var g = 0; g < groups.length; g++) {
            var arr = groups[g] || []
            for (var i = 0; i < arr.length && out.length < 6; i++)
                out.push(arr[i].name)
        }
        if (out.length === 0)
            return ""
        return out.join("  ·  ")
    }

    function statsLine(w) {
        var bits = []
        if (w.words) bits.push(w.words + " words")
        if (w.chapters) bits.push(w.chapters + " ch")
        if (w.kudos) bits.push(w.kudos + " kudos")
        if (w.updated) bits.push(w.updated)
        return bits.join("  ·  ")
    }

    // ---- pager ----
    Item {
        id: pager
        enabled: !root.showFilter && !root.showDetail
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 108

        Rectangle {
            anchors.top: parent.top
            width: parent.width
            height: 2
            color: "black"
        }

        Rectangle {
            id: prevButton
            anchors.left: parent.left
            anchors.leftMargin: 24
            anchors.verticalCenter: parent.verticalCenter
            width: 190
            height: 78
            radius: 10
            border.width: 2
            border.color: root.hasPrev ? "black" : "#bbbbbb"
            color: prevTap.pressed && root.hasPrev ? "#dddddd" : "white"

            Image {
                anchors.centerIn: parent
                source: "qrc:/ui/icons/chevron-left.svg"
                sourceSize.width: 48
                sourceSize.height: 48
                opacity: root.hasPrev ? 1 : 0.25
            }
            TapHandler {
                id: prevTap
                enabled: root.hasPrev && !root.loading
                onTapped: root.requestPage(Math.max(1, root.page - 1))
            }
        }

        Text {
            anchors.centerIn: parent
            text: "Page " + root.page
            font.pixelSize: 30
            color: "#555555"
        }

        Rectangle {
            id: nextButton
            anchors.right: parent.right
            anchors.rightMargin: 24
            anchors.verticalCenter: parent.verticalCenter
            width: 190
            height: 78
            radius: 10
            border.width: 2
            border.color: root.hasNext ? "black" : "#bbbbbb"
            color: nextTap.pressed && root.hasNext ? "#dddddd" : "white"

            Image {
                anchors.centerIn: parent
                source: "qrc:/ui/icons/chevron-right.svg"
                sourceSize.width: 48
                sourceSize.height: 48
                opacity: root.hasNext ? 1 : 0.25
            }
            TapHandler {
                id: nextTap
                enabled: root.hasNext && !root.loading
                onTapped: root.requestPage(root.page + 1)
            }
        }
    }

    // ---- empty / error state ----
    Column {
        enabled: !root.showFilter && !root.showDetail
        anchors.centerIn: parent
        anchors.verticalCenterOffset: -40
        spacing: 24
        visible: root.loadedOnce && root.works.length === 0

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: root.errorMsg !== "" ? root.errorMsg : "No works found"
            wrapMode: Text.Wrap
            font.pixelSize: 34
            color: "#666666"
        }

        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            width: 210
            height: 78
            radius: 10
            border.width: 2
            border.color: "black"
            color: retryTap.pressed ? "#dddddd" : "white"

            Text {
                anchors.centerIn: parent
                text: "Try again"
                font.pixelSize: 34
                color: "black"
            }
            TapHandler {
                id: retryTap
                onTapped: root.requestPage(root.page)
            }
        }
    }

    // ---- filter overlay ----
    Rectangle {
        id: filterPage
        visible: root.showFilter
        enabled: root.kbMode === ""
        anchors.fill: parent
        color: "white"
        z: 20

        Item {
            id: filterHeader
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: 150

            Text {
                anchors.left: parent.left
                anchors.leftMargin: 24
                anchors.verticalCenter: parent.verticalCenter
                text: "Filters"
                font.pixelSize: 50
                font.bold: true
                color: "black"
            }

            Rectangle {
                anchors.right: parent.right
                anchors.rightMargin: 24
                anchors.verticalCenter: parent.verticalCenter
                width: 160
                height: 86
                radius: 10
                border.width: 2
                border.color: "black"
                color: filterCloseTap.pressed ? "#dddddd" : "white"

                Text {
                    anchors.centerIn: parent
                    text: "Close"
                    font.pixelSize: 36
                    color: "black"
                }
                TapHandler {
                    id: filterCloseTap
                    onTapped: root.showFilter = false
                }
            }

            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 2
                color: "black"
            }
        }

        Flickable {
            id: filterScroll
            anchors.top: filterHeader.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: filterApply.top
            contentHeight: filterCol.height + 40
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Column {
                id: filterCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.topMargin: 20
                spacing: 12

                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    spacing: 20

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 56
                        height: 56
                        border.width: 2.5
                        border.color: "black"
                        color: root.showMature ? "black" : "white"
                        Image {
                            anchors.centerIn: parent
                            visible: root.showMature
                            source: "qrc:/ui/icons/check-white.svg"
                            sourceSize.width: 40
                            sourceSize.height: 40
                        }
                    }
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2
                        Text {
                            text: "Show mature works"
                            font.pixelSize: 32
                            color: "black"
                        }
                        Text {
                            text: "Mature and Explicit ratings"
                            font.pixelSize: 24
                            color: "#555555"
                        }
                    }
                    TapHandler {
                        onTapped: {
                            root.showMature = !root.showMature
                            if (!root.showMature && (root.ratingId === "12" || root.ratingId === "13"))
                                root.ratingId = ""
                        }
                    }
                }

                Item { width: 1; height: 4 }

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    text: "SORT BY"
                    font.pixelSize: 26
                    font.letterSpacing: 1
                    color: "#555555"
                }

                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    spacing: 12

                    Repeater {
                        model: [{ id: "", label: "Latest" }, { id: "kudos_count", label: "Kudos" },
                                { id: "word_count", label: "Words" }, { id: "hits", label: "Hits" }]
                        delegate: Rectangle {
                            width: 160
                            height: 76
                            radius: 10
                            border.width: 2
                            border.color: "black"
                            color: root.sortId === modelData.id ? "black" : (sortTap.pressed ? "#dddddd" : "white")
                            Text {
                                anchors.centerIn: parent
                                text: modelData.label
                                font.pixelSize: 30
                                color: root.sortId === modelData.id ? "white" : "black"
                            }
                            TapHandler {
                                id: sortTap
                                onTapped: root.sortId = modelData.id
                            }
                        }
                    }
                }

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    text: "RATING"
                    font.pixelSize: 26
                    font.letterSpacing: 1
                    color: "#555555"
                }

                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    spacing: 12

                    Repeater {
                        model: root.showMature
                            ? [{ id: "", label: "Any" }, { id: "10", label: "General" }, { id: "11", label: "Teen" },
                               { id: "12", label: "Mature" }, { id: "13", label: "Explicit" }]
                            : [{ id: "", label: "Any" }, { id: "10", label: "General" }, { id: "11", label: "Teen" }]
                        delegate: Rectangle {
                            width: 122
                            height: 76
                            radius: 10
                            border.width: 2
                            border.color: "black"
                            color: root.ratingId === modelData.id ? "black" : (ratingTap.pressed ? "#dddddd" : "white")
                            Text {
                                anchors.centerIn: parent
                                text: modelData.label
                                font.pixelSize: 28
                                color: root.ratingId === modelData.id ? "white" : "black"
                            }
                            TapHandler {
                                id: ratingTap
                                onTapped: root.ratingId = modelData.id
                            }
                        }
                    }
                }

                Item { width: 1; height: 8 }

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    text: "FANDOMS"
                    font.pixelSize: 26
                    font.letterSpacing: 1
                    color: "#555555"
                }

                Item {
                    width: parent.width
                    height: fanChips.implicitHeight
                    ChipFlow { id: fanChips; x: 24; width: parent.width - 48; tags: root.fandomTags; kind: "fandom" }
                }

                Rectangle {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    width: addFanLabel.implicitWidth + 72
                    height: 76
                    radius: 10
                    border.width: 2
                    border.color: "black"
                    color: addFanTap.pressed ? "#dddddd" : "white"
                    Text { id: addFanLabel; anchors.centerIn: parent; text: "+ Add a fandom"; font.pixelSize: 28; color: "black" }
                    TapHandler {
                        id: addFanTap
                        onTapped: { root.kbText = ""; root.kbMode = "fandom" }
                    }
                }

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    text: "INCLUDE TAGS"
                    font.pixelSize: 26
                    font.letterSpacing: 1
                    color: "#555555"
                }

                Item {
                    width: parent.width
                    height: incChips.implicitHeight
                    ChipFlow { id: incChips; x: 24; width: parent.width - 48; tags: root.includeTags; kind: "include" }
                }

                Rectangle {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    width: addIncLabel.implicitWidth + 72
                    height: 76
                    radius: 10
                    border.width: 2
                    border.color: "black"
                    color: addIncTap.pressed ? "#dddddd" : "white"
                    Text { id: addIncLabel; anchors.centerIn: parent; text: "+ Include a tag"; font.pixelSize: 28; color: "black" }
                    TapHandler {
                        id: addIncTap
                        onTapped: { root.kbText = ""; root.kbMode = "include" }
                    }
                }

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    text: "EXCLUDE TAGS"
                    font.pixelSize: 26
                    font.letterSpacing: 1
                    color: "#555555"
                }

                Item {
                    width: parent.width
                    height: excChips.implicitHeight
                    ChipFlow { id: excChips; x: 24; width: parent.width - 48; tags: root.excludeTags; kind: "exclude" }
                }

                Rectangle {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    width: addExcLabel.implicitWidth + 72
                    height: 76
                    radius: 10
                    border.width: 2
                    border.color: "black"
                    color: addExcTap.pressed ? "#dddddd" : "white"
                    Text { id: addExcLabel; anchors.centerIn: parent; text: "+ Exclude a tag"; font.pixelSize: 28; color: "black" }
                    TapHandler {
                        id: addExcTap
                        onTapped: { root.kbText = ""; root.kbMode = "exclude" }
                    }
                }

                Item { width: 1; height: 8 }

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    text: "ARCHIVE WARNINGS"
                    font.pixelSize: 26
                    font.letterSpacing: 1
                    color: "#555555"
                }

                Item {
                    width: parent.width
                    height: warnFlow.implicitHeight
                    Flow {
                        id: warnFlow
                        x: 24
                        width: parent.width - 48
                        spacing: 10

                        Repeater {
                            model: [{ id: "16", label: "No Archive Warnings Apply" },
                                    { id: "14", label: "Creator Chose Not To Use" },
                                    { id: "17", label: "Graphic Depictions Of Violence" },
                                    { id: "18", label: "Major Character Death" },
                                    { id: "19", label: "Rape/Non-Con" },
                                    { id: "20", label: "Underage" }]
                            delegate: Rectangle {
                                width: warnLabel.implicitWidth + 40
                                height: 70
                                radius: 8
                                border.width: 2
                                border.color: "black"
                                color: root.hasWarning(modelData.id) ? "black" : (warnTap.pressed ? "#dddddd" : "white")

                                Text {
                                    id: warnLabel
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    font.pixelSize: 28
                                    color: root.hasWarning(modelData.id) ? "white" : "black"
                                }
                                TapHandler {
                                    id: warnTap
                                    onTapped: root.toggleWarning(modelData.id)
                                }
                            }
                        }
                    }
                }

                Item { width: 1; height: 8 }
                Item { width: 1; height: 8 }

                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    spacing: 20

                    Rectangle {
                        width: 56
                        height: 56
                        border.width: 2.5
                        border.color: "black"
                        color: root.completeOnly ? "black" : "white"
                        Image {
                            anchors.centerIn: parent
                            visible: root.completeOnly
                            source: "qrc:/ui/icons/check-white.svg"
                            sourceSize.width: 40
                            sourceSize.height: 40
                        }
                        TapHandler {
                            onTapped: root.completeOnly = !root.completeOnly
                        }
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Complete works only"
                        font.pixelSize: 32
                        color: "black"
                    }
                }

                Item { width: 1; height: 8 }

                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    anchors.right: parent.right
                    anchors.rightMargin: 24
                    spacing: 16
                    visible: root.tagHref !== ""

                    Text {
                        width: parent.width - clearTag.width - 16
                        text: "Tag: " + root.tagName
                        elide: Text.ElideRight
                        font.pixelSize: 30
                        color: "black"
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Rectangle {
                        id: clearTag
                        width: 180
                        height: 70
                        radius: 10
                        border.width: 2
                        border.color: "black"
                        color: clearTagTap.pressed ? "#dddddd" : "white"
                        Text {
                            anchors.centerIn: parent
                            text: "Clear tag"
                            font.pixelSize: 28
                            color: "black"
                        }
                        TapHandler {
                            id: clearTagTap
                            onTapped: {
                                root.tagHref = ""
                                root.tagName = ""
                            }
                        }
                    }
                }
            }
        }

        Rectangle {
            id: filterApply
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 110
            color: "white"

            Rectangle {
                anchors.top: parent.top
                width: parent.width
                height: 2
                color: "black"
            }

            Rectangle {
                anchors.centerIn: parent
                width: 260
                height: 82
                radius: 10
                color: applyTap.pressed ? "#444444" : "black"

                Text {
                    anchors.centerIn: parent
                    text: "Apply filters"
                    font.pixelSize: 34
                    color: "white"
                }
                TapHandler {
                    id: applyTap
                    onTapped: {
                        root.showFilter = false
                        root.requestPage(1)
                    }
                }
            }
        }
    }

    // ---- work detail overlay ----
    Rectangle {
        id: detailPage
        visible: root.showDetail && root.detail !== null
        enabled: root.kbMode === ""   // the folder/tag entry overlay sits on top
        anchors.fill: parent
        color: "white"
        z: 30

        Item {
            id: detailHeader
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: 150

            Rectangle {
                id: backButton
                anchors.left: parent.left
                anchors.leftMargin: 24
                anchors.verticalCenter: parent.verticalCenter
                width: 150
                height: 86
                radius: 10
                border.width: 2
                border.color: "black"
                color: backTap.pressed ? "#dddddd" : "white"

                Image {
                    anchors.centerIn: parent
                    source: "qrc:/ui/icons/chevron-left.svg"
                    sourceSize.width: 48
                    sourceSize.height: 48
                }
                TapHandler {
                    id: backTap
                    onTapped: root.showDetail = false
                }
            }

            Text {
                anchors.left: backButton.right
                anchors.leftMargin: 20
                anchors.right: saveButton.left
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                text: "Work"
                font.pixelSize: 42
                font.bold: true
                color: "black"
            }

            Rectangle {
                id: saveButton
                anchors.right: parent.right
                anchors.rightMargin: 24
                anchors.verticalCenter: parent.verticalCenter
                width: 250
                height: 86
                radius: 10
                color: root.saving ? "#777777" : "black"

                Text {
                    anchors.centerIn: parent
                    text: root.saving ? "Saving…" : "Save to library"
                    font.pixelSize: 30
                    color: "white"
                }
                TapHandler {
                    id: saveTap
                    enabled: !root.saving
                    onTapped: root.saveWork(root.detail)
                }
            }

            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 2
                color: "black"
            }
        }

        // destination folder for Save to library — tap to change
        Rectangle {
            id: folderBar
            anchors.top: detailHeader.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            height: 108
            color: "white"

            Rectangle {
                id: folderButton
                anchors.left: parent.left
                anchors.leftMargin: 24
                anchors.right: parent.right
                anchors.rightMargin: 24
                anchors.verticalCenter: parent.verticalCenter
                height: 84
                radius: 10
                border.width: 2
                border.color: "black"
                color: folderTap.pressed ? "#dddddd" : "white"

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 20
                    anchors.right: folderChevron.left
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Save to folder: " + root.libraryFolder
                    elide: Text.ElideMiddle
                    font.pixelSize: 32
                    color: "black"
                }
                Image {
                    id: folderChevron
                    anchors.right: parent.right
                    anchors.rightMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    source: "qrc:/ui/icons/chevron-right.svg"
                    sourceSize.width: 36
                    sourceSize.height: 36
                }
                TapHandler {
                    id: folderTap
                    onTapped: root.openFolderEntry()
                }
            }

            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 2
                color: "black"
            }
        }

        ScreenModeItem {
            id: detailMode
            anchors.top: folderBar.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            mode: detailScroll.moving ? ScreenModeItem.Animation : ScreenModeItem.Content

            Flickable {
                id: detailScroll
                anchors.fill: parent
                contentHeight: detailCol.height + 60
                clip: true
                boundsBehavior: Flickable.StopAtBounds

            Column {
                id: detailCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.topMargin: 20
                anchors.leftMargin: 24
                anchors.rightMargin: 24
                spacing: 22

                Text {
                    width: parent.width
                    text: (root.detail && root.detail.title) || ""
                    wrapMode: Text.Wrap
                    font.pixelSize: 50
                    font.bold: true
                    color: "black"
                }

                Text {
                    width: parent.width
                    text: "by " + ((root.detail && root.detail.author) || "Anonymous")
                    wrapMode: Text.Wrap
                    font.pixelSize: 34
                    color: "#333333"
                }

                Text {
                    width: parent.width
                    text: root.detail === null ? "" : [root.detail.rating, root.detail.warnings_text,
                        root.detail.category, root.detail.complete ? "Complete" : "In progress"]
                        .filter(function (x) { return x && x !== "" }).join(" · ")
                    wrapMode: Text.Wrap
                    font.pixelSize: 30
                    color: "#555555"
                }

                Text {
                    width: parent.width
                    text: root.detail === null ? "" : root.statsLine(root.detail)
                    wrapMode: Text.Wrap
                    font.pixelSize: 30
                    color: "#666666"
                }

                Text {
                    width: parent.width
                    text: root.detail === null ? "" : ((root.detail.summary || "") !== "" ? root.detail.summary : "No summary.")
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    font.pixelSize: 32
                    lineHeight: 1.2
                    color: "#222222"
                }

                Repeater {
                    model: root.detail === null ? [] : [
                        { head: "Fandoms", tags: root.detail.fandoms || [] },
                        { head: "Relationships", tags: root.detail.relationships || [] },
                        { head: "Characters", tags: root.detail.characters || [] },
                        { head: "Other tags", tags: root.detail.freeforms || [] }
                    ]
                    delegate: Column {
                        width: detailCol.width
                        visible: modelData.tags.length > 0
                        spacing: 10

                        Text {
                            text: modelData.head.toUpperCase()
                            font.pixelSize: 28
                            font.letterSpacing: 1
                            font.bold: true
                            color: "#555555"
                        }

                        Text {
                            width: parent.width
                            text: modelData.tags.map(function (t) { return t.name }).join(", ")
                            wrapMode: Text.Wrap
                            font.pixelSize: 32
                            lineHeight: 1.2
                            color: "#222222"
                        }
                    }
                }
            }
        }
        }
    }

    // ---- include/exclude tag chip list ----
    component ChipFlow: Flow {
        id: chipFlow
        property var tags: []
        property string kind: "include"
        spacing: 10

        Repeater {
            model: chipFlow.tags
            delegate: Rectangle {
                width: Math.min(chipText.implicitWidth + 84, chipFlow.width)
                height: 70
                radius: 8
                border.width: 2
                border.color: "black"
                color: chipTap.pressed ? "#dddddd" : "white"

                Text {
                    id: chipText
                    anchors.left: parent.left
                    anchors.leftMargin: 14
                    anchors.right: parent.right
                    anchors.rightMargin: 42
                    anchors.verticalCenter: parent.verticalCenter
                    text: (chipFlow.kind === "include" ? "+ " : (chipFlow.kind === "fandom" ? "" : "− ")) + modelData
                    elide: Text.ElideRight
                    font.pixelSize: 28
                    color: "black"
                }
                Image {
                    anchors.right: parent.right
                    anchors.rightMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    source: "qrc:/ui/icons/x.svg"
                    sourceSize.width: 30
                    sourceSize.height: 30
                }
                TapHandler {
                    id: chipTap
                    onTapped: root.removeTag(chipFlow.kind, index)
                }
            }
        }
    }

    // ---- tag / folder entry: the native xochitl keyboard comes up for the focused TextInput ----
    function commitKb(chosen) {
        var name = (chosen || root.kbText).trim()
        if (root.kbMode === "folder") {
            // the backend cleans the input (empty = default folder) and replies msgFolderSet
            root.folderCommitted = true
            backend.sendMessage(root.msgFolder, JSON.stringify({ folder: name }))
            root.kbMode = ""
            root.kbText = ""
            root.kbMatches = []
            root.kbSearching = false
            return
        }
        if (name === "")
            return
        var kind = root.kbMode
        var ok = root.addTagToList(kind, name)
        root.toast = ok ? ((kind === "include" ? "Include: "
                          : (kind === "fandom" ? "Fandom: " : "Exclude: ")) + name)
                        : ("Already in the " + kind + " list: " + name)
        toastTimer.restart()
        root.kbMode = ""
        root.kbText = ""
        root.kbMatches = []
        root.kbSearching = false
    }

    Rectangle {
        id: kbPage
        visible: root.kbMode !== ""
        enabled: root.kbMode !== ""
        anchors.fill: parent
        color: "white"
        z: 60

        onVisibleChanged: {
            if (visible) {
                root.kbMatches = []
                root.kbSearching = false
                if (root.kbMode === "folder") {
                    root.kbText = root.libraryFolder
                    kbInput.text = root.libraryFolder
                    kbInput.forceActiveFocus()
                    kbInput.selectAll()
                } else {
                    root.kbText = ""
                    kbInput.text = ""
                    kbInput.forceActiveFocus()
                }
            }
        }

        Timer {
            id: kbDebounce
            interval: 350
            repeat: false
            onTriggered: root.tagSearch(root.kbText.trim())
        }

        Item {
            id: kbHeader
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: 150

            Text {
                anchors.left: parent.left
                anchors.leftMargin: 24
                anchors.right: kbCancel.left
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                text: root.kbMode === "include" ? "Include a tag"
                      : (root.kbMode === "fandom" ? "Add a fandom"
                      : (root.kbMode === "folder" ? "Save to folder" : "Exclude a tag"))
                elide: Text.ElideRight
                font.pixelSize: 46
                font.bold: true
                color: "black"
            }

            Rectangle {
                id: kbCancel
                anchors.right: parent.right
                anchors.rightMargin: 24
                anchors.verticalCenter: parent.verticalCenter
                width: 170
                height: 86
                radius: 10
                border.width: 2
                border.color: "black"
                color: kbCancelTap.pressed ? "#dddddd" : "white"

                Text {
                    anchors.centerIn: parent
                    text: "Cancel"
                    font.pixelSize: 34
                    color: "black"
                }
                TapHandler {
                    id: kbCancelTap
                    onTapped: {
                        root.kbMode = ""
                        root.kbText = ""
                    }
                }
            }

            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 2
                color: "black"
            }
        }

        Item {
            id: kbEntry
            anchors.top: kbHeader.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            height: 150

            Rectangle {
                id: kbBox
                anchors.left: parent.left
                anchors.leftMargin: 24
                anchors.right: kbAdd.left
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                height: 110
                radius: 10
                border.width: 2
                border.color: kbInput.activeFocus ? "black" : "#888888"
                color: "white"

                TextInput {
                    id: kbInput
                    anchors.left: parent.left
                    anchors.leftMargin: 20
                    anchors.right: parent.right
                    anchors.rightMargin: 20
                    anchors.verticalCenter: parent.verticalCenter
                    font.pixelSize: 40
                    color: "black"
                    selectionColor: "#cccccc"
                    selectedTextColor: "black"
                    inputMethodHints: Qt.ImhNoPredictiveText
                    onTextEdited: {
                        root.kbText = kbInput.text
                        root.kbMatches = []
                        if (root.kbMode === "folder") {
                            root.kbSearching = false
                        } else {
                            root.kbSearching = root.kbText.trim().length >= 2
                            kbDebounce.restart()
                        }
                    }
                    onAccepted: root.commitKb()
                }
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 20
                    anchors.verticalCenter: parent.verticalCenter
                    visible: kbInput.text === ""
                    text: root.kbMode === "fandom" ? "Type a fandom…"
                        : (root.kbMode === "folder" ? "Folder name…" : "Type a tag…")
                    font.pixelSize: 40
                    color: "#888888"
                }
            }

            Rectangle {
                id: kbAdd
                anchors.right: parent.right
                anchors.rightMargin: 24
                anchors.verticalCenter: parent.verticalCenter
                width: 170
                height: 110
                radius: 10
                color: (root.kbMode !== "folder" && root.kbText.trim() === "") ? "#888888" : (kbAddTap.pressed ? "#444444" : "black")

                Text {
                    anchors.centerIn: parent
                    text: root.kbMode === "folder" ? "Save" : "Add"
                    font.pixelSize: 36
                    color: "white"
                }
                TapHandler {
                    id: kbAddTap
                    enabled: root.kbMode === "folder" || root.kbText.trim() !== ""
                    onTapped: root.commitKb()
                }
            }
        }

        // matching tags from AO3's autocomplete; tap one to add it
        Flickable {
            anchors.top: kbEntry.bottom
            anchors.topMargin: 8
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            contentHeight: kbMatchCol.height + 40
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Column {
                id: kbMatchCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                spacing: 10

                Text {
                    x: 24
                    width: parent.width - 48
                    visible: root.kbSearching
                    text: "Searching…"
                    font.pixelSize: 30
                    color: "#666666"
                }

                Text {
                    x: 24
                    width: parent.width - 48
                    visible: root.kbMode === "folder"
                    wrapMode: Text.Wrap
                    text: "Use / for subfolders (e.g. Projects/AO3). Leave empty for AO3."
                    font.pixelSize: 28
                    color: "#666666"
                }

                Text {
                    x: 24
                    width: parent.width - 48
                    visible: root.kbMode !== "folder" && root.kbText.trim().length >= 2 && !root.kbSearching && root.kbMatches.length === 0
                    wrapMode: Text.Wrap
                    text: "No matching tags — tap Add to use what you typed"
                    font.pixelSize: 28
                    color: "#666666"
                }

                Repeater {
                    model: root.kbMatches
                    delegate: Rectangle {
                        x: 24
                        width: kbMatchCol.width - 48
                        height: 84
                        radius: 8
                        border.width: 1.5
                        border.color: "#888888"
                        color: matchTap.pressed ? "#dddddd" : "white"

                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: 16
                            anchors.right: parent.right
                            anchors.rightMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            text: modelData
                            elide: Text.ElideRight
                            font.pixelSize: 30
                            color: "black"
                        }
                        TapHandler {
                            id: matchTap
                            onTapped: root.commitKb(modelData)
                        }
                    }
                }
            }
        }
    }

    // ---- toast ----
    Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: pager.top
        anchors.bottomMargin: 16
        width: Math.min(parent.width - 48, toastText.implicitWidth + 48)
        height: 96
        radius: 10
        color: "black"
        visible: root.toast !== ""
        z: 40

        Text {
            id: toastText
            anchors.centerIn: parent
            width: parent.width - 32
            text: root.toast
            wrapMode: Text.Wrap
            maximumLineCount: 2
            elide: Text.ElideRight
            font.pixelSize: 28
            color: "white"
        }
    }
}
