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
    readonly property int msgResults: 100
    readonly property int msgSaved: 101
    readonly property int msgError: 102

    // browse state (mirrors the backend's state.json)
    property string tagHref: ""
    property string tagName: ""
    property string ratingId: ""
    property bool completeOnly: false
    property string sortId: ""      // "" latest, kudos_count, word_count, hits
    property var includeTags: []
    property var excludeTags: []
    property var fandomTags: []
    property string kbMode: ""      // "" | "include" | "exclude" (on-screen keyboard)
    property string kbText: ""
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
        if (id === "10") return "Gen"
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
        if (root.completeOnly) bits.push("Complete only")
        if (root.fandomTags.length > 0) bits.push("fandom: " + root.fandomTags.join(", "))
        if (root.includeTags.length > 0) bits.push("+" + root.includeTags.join(", +"))
        if (root.excludeTags.length > 0) bits.push("−" + root.excludeTags.join(", −"))
        if (bits.length === 1)
            return "Latest works"
        return bits.join(" · ")
    }

    function hasFilters() {
        return root.ratingId !== "" || root.completeOnly || root.sortId !== ""
            || root.tagHref !== "" || root.includeTags.length > 0 || root.excludeTags.length > 0
            || root.fandomTags.length > 0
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

    function addTagFromDetail(kind, name) {
        var ok = root.addTagToList(kind, name)
        root.toast = ok ? ((kind === "include" ? "Included: " : "Excluded: ") + name + " — Apply in Filter")
                        : ("Already in " + kind + " list: " + name)
        toastTimer.restart()
    }

    function requestPage(p) {
        root.page = p
        root.loading = true
        root.errorMsg = ""
        root.status = "Loading…"
        backend.sendMessage(root.msgBrowse, JSON.stringify({
            tag_href: root.tagHref, tag_name: root.tagName, rating: root.ratingId,
            complete: root.completeOnly, sort: root.sortId,
            include_tags: root.includeTags, exclude_tags: root.excludeTags,
            fandom_tags: root.fandomTags, page: p
        }))
    }

    function openTag(name, href) {
        root.showDetail = false
        root.tagName = name
        root.tagHref = href
        root.page = 1
        root.requestPage(1)
        root.toast = "Tag: " + name
        toastTimer.restart()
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
                root.completeOnly = p.complete === true
                root.sortId = p.sort || ""
                root.includeTags = p.include_tags || []
                root.excludeTags = p.exclude_tags || []
                root.fandomTags = p.fandom_tags || []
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
            } else if (type === root.msgSaved) {
                var s = JSON.parse(contents)
                root.saving = false
                if (s.ok === true) {
                    root.toast = "Saved to library: " + (s.title || "")
                } else {
                    root.toast = "Save failed: " + (s.error || "unknown error")
                }
                toastTimer.restart()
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
                text: "AO3"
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
        mode: ScreenModeItem.Animation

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

            Text {
                anchors.centerIn: parent
                text: "‹ Prev"
                font.pixelSize: 34
                color: root.hasPrev ? "black" : "#aaaaaa"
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

            Text {
                anchors.centerIn: parent
                text: "Next ›"
                font.pixelSize: 34
                color: root.hasNext ? "black" : "#aaaaaa"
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
                        model: [{ id: "", label: "Any" }, { id: "10", label: "Gen" }, { id: "11", label: "Teen" },
                                { id: "12", label: "Mature" }, { id: "13", label: "Explicit" }]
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
                    width: 230
                    height: 76
                    radius: 10
                    border.width: 2
                    border.color: "black"
                    color: addFanTap.pressed ? "#dddddd" : "white"
                    Text { anchors.centerIn: parent; text: "+ Add a fandom"; font.pixelSize: 28; color: "black" }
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

                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: 24
                    spacing: 12

                    Rectangle {
                        width: 230
                        height: 76
                        radius: 10
                        border.width: 2
                        border.color: "black"
                        color: addIncTap.pressed ? "#dddddd" : "white"
                        Text { anchors.centerIn: parent; text: "+ Include a tag"; font.pixelSize: 28; color: "black" }
                        TapHandler {
                            id: addIncTap
                            onTapped: { root.kbText = ""; root.kbMode = "include" }
                        }
                    }

                    Rectangle {
                        width: 230
                        height: 76
                        radius: 10
                        border.width: 2
                        border.color: "black"
                        color: addExcTap.pressed ? "#dddddd" : "white"
                        Text { anchors.centerIn: parent; text: "+ Exclude a tag"; font.pixelSize: 28; color: "black" }
                        TapHandler {
                            id: addExcTap
                            onTapped: { root.kbText = ""; root.kbMode = "exclude" }
                        }
                    }
                }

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
                        Text {
                            anchors.centerIn: parent
                            visible: root.completeOnly
                            text: "✓"
                            font.pixelSize: 42
                            font.bold: true
                            color: "white"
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

                Text {
                    anchors.centerIn: parent
                    text: "‹ Back"
                    font.pixelSize: 34
                    color: "black"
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

        Flickable {
            id: detailScroll
            anchors.top: detailHeader.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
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
                spacing: 12

                Text {
                    width: parent.width
                    text: (root.detail && root.detail.title) || ""
                    wrapMode: Text.Wrap
                    font.pixelSize: 40
                    font.bold: true
                    color: "black"
                }

                Text {
                    width: parent.width
                    text: "by " + ((root.detail && root.detail.author) || "Anonymous")
                    wrapMode: Text.Wrap
                    font.pixelSize: 30
                    color: "#333333"
                }

                Text {
                    width: parent.width
                    text: root.detail === null ? "" : [root.detail.rating, root.detail.warnings_text,
                        root.detail.category, root.detail.complete ? "Complete" : "In progress"]
                        .filter(function (x) { return x && x !== "" }).join(" · ")
                    wrapMode: Text.Wrap
                    font.pixelSize: 26
                    color: "#555555"
                }

                Text {
                    width: parent.width
                    text: root.detail === null ? "" : root.statsLine(root.detail)
                    wrapMode: Text.Wrap
                    font.pixelSize: 26
                    color: "#666666"
                }

                Text {
                    width: parent.width
                    text: root.detail === null ? "" : ((root.detail.summary || "") !== "" ? root.detail.summary : "No summary.")
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    font.pixelSize: 28
                    color: "#222222"
                }

                Text {
                    width: parent.width
                    visible: root.detail !== null
                    text: "Tap a tag to browse it · + adds it to your include filter · − to exclude it"
                    wrapMode: Text.Wrap
                    font.pixelSize: 24
                    color: "#666666"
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
                        spacing: 4

                        Text {
                            text: modelData.head.toUpperCase()
                            font.pixelSize: 24
                            font.letterSpacing: 1
                            font.bold: true
                            color: "#555555"
                        }

                        Repeater {
                            model: modelData.tags
                            delegate: Rectangle {
                                width: detailCol.width
                                height: 78
                                radius: 8
                                border.width: 1.5
                                border.color: "#888888"
                                color: "white"

                                // tapping the name browses the tag; the two small
                                // buttons add it to the include / exclude lists
                                Rectangle {
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    anchors.right: minusBtn.left
                                    color: nameTap.pressed ? "#e2e2e2" : "transparent"

                                    Text {
                                        anchors.left: parent.left
                                        anchors.leftMargin: 16
                                        anchors.right: parent.right
                                        anchors.rightMargin: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: modelData.name
                                        elide: Text.ElideRight
                                        font.pixelSize: 30
                                        color: "black"
                                    }
                                    TapHandler {
                                        id: nameTap
                                        onTapped: root.openTag(modelData.name, modelData.href)
                                    }
                                }

                                Rectangle {
                                    id: minusBtn
                                    anchors.right: plusBtn.left
                                    anchors.rightMargin: 8
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 62
                                    height: 62
                                    radius: 8
                                    border.width: 1.5
                                    border.color: "black"
                                    color: minusTap.pressed ? "#dddddd" : "white"

                                    Text {
                                        anchors.centerIn: parent
                                        text: "−"
                                        font.pixelSize: 40
                                        color: "black"
                                    }
                                    TapHandler {
                                        id: minusTap
                                        onTapped: root.addTagFromDetail("exclude", modelData.name)
                                    }
                                }

                                Rectangle {
                                    id: plusBtn
                                    anchors.right: parent.right
                                    anchors.rightMargin: 8
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 62
                                    height: 62
                                    radius: 8
                                    border.width: 1.5
                                    border.color: "black"
                                    color: plusTap.pressed ? "#dddddd" : "white"

                                    Text {
                                        anchors.centerIn: parent
                                        text: "+"
                                        font.pixelSize: 40
                                        color: "black"
                                    }
                                    TapHandler {
                                        id: plusTap
                                        onTapped: root.addTagFromDetail("include", modelData.name)
                                    }
                                }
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
                Text {
                    anchors.right: parent.right
                    anchors.rightMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    text: "✕"
                    font.pixelSize: 28
                    color: "#555555"
                }
                TapHandler {
                    id: chipTap
                    onTapped: root.removeTag(chipFlow.kind, index)
                }
            }
        }
    }

    // ---- on-screen keyboard (AppLoad's own keyboard is external-apps only) ----
    readonly property var kbRows: [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l", "'"],
        ["z", "x", "c", "v", "b", "n", "m", "-", "/", "."],
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["space", "&", "(", ")", "!", "+", ":", "?"]
    ]
    readonly property real kbKeyW: Math.floor((root.width - 48 - 9 * 8) / 10)

    Rectangle {
        id: kbPage
        visible: root.kbMode !== ""
        enabled: root.kbMode !== ""
        anchors.fill: parent
        color: "white"
        z: 60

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
                      : (root.kbMode === "fandom" ? "Add a fandom" : "Exclude a tag")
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
                anchors.right: kbBack.left
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                height: 110
                radius: 10
                border.width: 2
                border.color: "black"
                color: "white"

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 20
                    anchors.right: parent.right
                    anchors.rightMargin: 20
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.kbText === "" ? "Type a tag…" : root.kbText
                    elide: Text.ElideRight
                    font.pixelSize: 40
                    color: root.kbText === "" ? "#888888" : "black"
                }
            }

            Rectangle {
                id: kbBack
                anchors.right: kbAdd.left
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                width: 130
                height: 110
                radius: 10
                border.width: 2
                border.color: "black"
                color: kbBackTap.pressed ? "#dddddd" : "white"

                Text {
                    anchors.centerIn: parent
                    text: "⌫"
                    font.pixelSize: 46
                    color: "black"
                }
                TapHandler {
                    id: kbBackTap
                    onTapped: {
                        if (root.kbText.length > 0)
                            root.kbText = root.kbText.slice(0, root.kbText.length - 1)
                    }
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
                color: root.kbText.trim() === "" ? "#888888" : (kbAddTap.pressed ? "#444444" : "black")

                Text {
                    anchors.centerIn: parent
                    text: "Add"
                    font.pixelSize: 36
                    color: "white"
                }
                TapHandler {
                    id: kbAddTap
                    enabled: root.kbText.trim() !== ""
                    onTapped: {
                        var name = root.kbText.trim()
                        var ok = root.addTagToList(root.kbMode, name)
                        root.toast = ok ? ((root.kbMode === "include" ? "Include: "
                                          : (root.kbMode === "fandom" ? "Fandom: " : "Exclude: ")) + name)
                                        : ("Already in the " + root.kbMode + " list: " + name)
                        toastTimer.restart()
                        root.kbMode = ""
                        root.kbText = ""
                    }
                }
            }
        }

        Column {
            id: kbKeys
            anchors.top: kbEntry.bottom
            anchors.topMargin: 8
            anchors.left: parent.left
            anchors.right: parent.right
            spacing: 10

            Repeater {
                model: root.kbRows
                delegate: Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: 8
                    Repeater {
                        model: modelData
                        delegate: Rectangle {
                            width: modelData === "space" ? root.kbKeyW * 3 + 16 : root.kbKeyW
                            height: 96
                            radius: 8
                            border.width: 2
                            border.color: "black"
                            color: keyTap.pressed ? "#bbbbbb" : "white"

                            Text {
                                anchors.centerIn: parent
                                text: modelData
                                font.pixelSize: modelData === "space" ? 28 : 40
                                color: "black"
                            }
                            TapHandler {
                                id: keyTap
                                onTapped: {
                                    if (root.kbText.length >= 40)
                                        return
                                    root.kbText = root.kbText + (modelData === "space" ? " " : modelData)
                                }
                            }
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
