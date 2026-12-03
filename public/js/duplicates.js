/**
 * Duplicate Operations
 */
import * as LRR from "./mod/common.js";
import * as Server from "./mod/server.js";
import I18N from "i18n";

const Duplicates = {};


Duplicates.initializeAll = function () {
    // bind events to DOM
    $(document).on("click.goback", "#goback", () => { window.location.replace("./"); });
    $(document).on("mouseenter.thumbnail-wrapper", ".thumbnail-wrapper", (e) => $(e.currentTarget).find(".thumbnail-popover").show());
    $(document).on("mouseleave.thumbnail-wrapper", ".thumbnail-wrapper", (e) => $(e.currentTarget).find(".thumbnail-popover").hide());

    $(document).on("click.find-duplicates", ".find-duplicates", Duplicates.findDuplicates);
    $(document).on("click.clear-duplicates", ".clear-duplicates", () => { window.location.href = new LRR.ApiURL("/duplicates?delete=1"); });
    $(document).on("click.delete-archive", ".delete-archive", Duplicates.deleteArchive);
    $(document).on("click.delete-selected", ".delete-selected", Duplicates.deleteArchives);
    $(document).on("click.not-duplicate", ".not-duplicate", Duplicates.markNotDuplicate);
    $(document).on("click.not-contained", ".not-contained", Duplicates.markNotContained);
    $(document).on("click.compare-pair", ".compare-pair", Duplicates.comparePair);
    $(document).on("click.undo-mark", ".undo-mark", Duplicates.undoMark);

    let dupeMinionJob = localStorage.getItem("dupeMinionJob");
    if (dupeMinionJob !== null) {
        // If we are searching for duplicates, show the processing message
        $(".find-duplicates").hide();
        $("#dupe-settings").hide();
        $("#processing").show();
        Duplicates.showProgress(null);

        Duplicates.pollMinionJob(dupeMinionJob);
    }

    if (localStorage.getItem("previousDupeJob") !== null) {
        // Remove the previous job from localStorage
        localStorage.removeItem("previousDupeJob");
        // We had a previous job, show the "no duplicates" message if there's no dupe data on the page
        $("#nodupes").show();
    }

    $(document).on("change.duplicate-select-condition", ".duplicate-select-condition", Duplicates.conditionChange);
};

/**
 * Sends a POST request to queue a find_duplicates job,
 * detecting archive duplicates by comparing their pages.
 */
Duplicates.findDuplicates = function () {

    // The server falls back to its defaults for anything that isn't a number
    const settings = ["#dupe-threshold", "#dupe-coverage"].map((input) => $(input).val());
    const args = encodeURIComponent(JSON.stringify(settings));

    $(".find-duplicates").hide();
    $("#dupe-settings").hide();
    $("#processing").show();
    Duplicates.showProgress(null);

    Server.callAPI(`/api/minion/find_duplicates/queue?args=${args}&priority=0`, "POST",
        "Queued up a job to find duplicates! Stay tuned for updates or check the Minion console.",
        I18N.MinionSendError,
        (data) => {
            // Disable the buttons to avoid accidental double-clicks.
            $(".find-duplicates").prop("disabled", true);
            localStorage.dupeMinionJob = data.job;

            Duplicates.pollMinionJob(data.job);
        },
    );
};

/**
 * Shows the progress of the running find_duplicates job.
 * @param {*} notes The job's notes, or null while it hasn't started
 */
Duplicates.showProgress = function (notes) {
    const bar = $("#dupe-progress-bar");
    if (!notes || !notes.phase) {
        $("#dupe-progress-text").text(I18N.DupeWaiting);
        bar.hide();
        return;
    }

    const processed = notes.processed || 0;
    const total = notes.total || 0;
    $("#dupe-progress-text").text(notes.phase === "hashing" ? I18N.DupeHashing(processed, total, notes.failed || 0) : I18N.DupeComparing);

    // Without a total yet, a bar with no value shows as busy
    if (total > 0) bar.attr("max", total).val(processed);
    else bar.removeAttr("value");
    bar.show();
};

Duplicates.pollMinionJob = function (job) {
    // Check minion job state periodically while we're on this page
    Server.checkJobStatus(
        job,
        true,
        () => {
            // Refresh the window so that the newly found duplicates are shown.
            // Make sure the URL doesn't contain delete=1 so we don't instantly delete them.
            if (window.location.href.includes("delete=1")) {
                window.location.href = window.location.href.replace(/delete=1/, "");
            }
            else {
                // If the job is done, reload the page to show the results.
                let job = localStorage.getItem("dupeMinionJob");
                localStorage.setItem("previousDupeJob", job);
                localStorage.removeItem("dupeMinionJob");
                window.location.reload();
            }
        },
        () => {
            // The scan failed or was refused (checkJobStatus already shows why): offer to start one again
            localStorage.removeItem("dupeMinionJob");
            $(".find-duplicates").prop("disabled", false).show();
            $("#dupe-settings").show();
            $("#processing").hide();
        },
        Duplicates.showProgress,
    );
};

/**
 * Takes archives off the page once they were deleted or marked: their rows go, and their group once a
 * single archive is left in it. The archives left stay together until the page is reloaded, even if a
 * removed one was all that linked them.
 * On the Contained tab a group is a parent and the archives contained in it: it also goes with its
 * parent.
 * @param {*} rows The archives' rows
 */
Duplicates.removeRows = function (rows) {
    const groups = rows.closest(".dupe-group");
    rows.filter(".dupe-parent-row").closest(".dupe-group").remove();
    rows.remove();
    groups.filter((_, group) => $(group).find("tr[data-id]").length < 2).remove();
    // The template stripes rows by their position: stripe the rows left again
    groups.each((_, group) => $(group).find("tr.gtr0, tr.gtr1").each((i, row) => $(row).removeClass("gtr0 gtr1").addClass(`gtr${i % 2}`)));
};

Duplicates.compareDuplicates = function (rows, field, fieldType, order = "desc") {
    var values = [];
    var rowToExclude = null;

    // Determine comparator and starting value based on order
    var comparator = order === "asc" ? Math.min : Math.max;
    var targetValue = order === "asc" ? Infinity : -Infinity;

    // Function to parse the value based on the field type
    function parseValue(value) {
        if (fieldType === "integer") {
            return parseInt(value, 10);
        } else if (fieldType === "float") {
            return parseFloat(value);
        } else if (fieldType === "date") {
            return new Date(value).getTime();
        }
        return value;
    }
    // Iterate over rows to find the target row based on the comparator
    rows.each(function () {
        var row = $(this);
        var value = parseValue(row.find(`.${field}`).text());
        values.push(value);

        if (comparator(value, targetValue) === value) {
            targetValue = value;
            rowToExclude = row;
        }
    });

    // Do not check anything if all values are equal
    var allEqual = values.every((val) => val === values[0]);
    if (allEqual) return;

    // Iterate over rows again to check the checkbox for all rows except the target row
    rows.each(function () {
        var row = $(this);
        if (rowToExclude && row[0] !== rowToExclude[0]) {
            row.find(".form-check-input").prop("checked", true);
        }
    });
};

Duplicates.conditionChange = function (event) {
    var option = $(event.target).val();

    // Clear current selection
    $(".form-check-input").prop("checked", false);

    // Early return if none should be selected
    if (option === "none") {
        return;
    }

    $(".dupe-group").each((_, group) => {
        const rowsInGroup = $(group).find("tbody tr");

        // Compare rows in group according to selected option
        switch (option) {
            case "less-tags":
                Duplicates.compareDuplicates(rowsInGroup, "tag-count", "integer");
                break;
            case "less-size":
                Duplicates.compareDuplicates(rowsInGroup, "file-size", "float");
                break;
            case "less-pages":
                Duplicates.compareDuplicates(rowsInGroup, "page-count", "integer");
                break;
            case "not-old":
                Duplicates.compareDuplicates(rowsInGroup, "date-added", "date");
                break;
            case "not-young":
                Duplicates.compareDuplicates(rowsInGroup, "date-added", "date", "asc");
                break;
        };
    });
};

/**
 * Marks an archive against others, or undoes it.
 * @param {string} action The kind of mark ("not-duplicate", "not-contained"), followed by "/undo" to undo it
 * @param {string} id The archive
 * @param {string[]} others The archives it's marked against
 * @param {function} callback Called once the server has done it
 */
Duplicates.postMark = function (action, id, others, callback) {
    const params = [`a=${id}`, ...others.map((other) => `b=${other}`)].join("&");
    Server.callAPI(`/duplicates/${action}?${params}`, "POST", null, I18N.GenericReponseError, callback);
};

/**
 * Never group the clicked archive with the rest of its group again.
 */
Duplicates.markNotDuplicate = function (event) {
    const row = $(event.currentTarget).closest("tr");
    const others = row.siblings().map((_, other) => other.dataset.id).get();
    Duplicates.postMark("not-duplicate", row.attr("data-id"), others, () => Duplicates.removeRows(row));
};

/**
 * Stop listing the clicked archive as contained in the parent it's under.
 */
Duplicates.markNotContained = function (event) {
    const row = $(event.currentTarget).closest("tr");
    const parent = row.siblings(".dupe-parent-row").attr("data-id");
    Duplicates.postMark("not-contained", row.attr("data-id"), [parent], () => Duplicates.removeRows(row));
};

Duplicates.undoMark = function (event) {
    const { kind, a, b } = event.currentTarget.dataset;
    // Undoing can join groups again, which only the server can work out
    Duplicates.postMark(`${kind}/undo`, a, [b], () => window.location.reload());
};

Duplicates.deleteArchive = function (event) {
    const id = $(event.currentTarget).closest("tr").attr("data-id");
    LRR.showPopUp({
        text: I18N.ConfirmArchiveDeletion,
        icon: "warning",
        showCancelButton: true,
        focusConfirm: false,
        confirmButtonText: I18N.ConfirmYes,
        reverseButtons: true,
        confirmButtonColor: "#d33",
    }).then((result) => {
        if (result.isConfirmed) {
            // Every row of the archive: on the Contained tab it can be in several parents
            Server.deleteArchive(id, () => Duplicates.removeRows($(`tr[data-id='${id}']`)));
        }
    });
};

Duplicates.deleteArchives = function () {
    LRR.showPopUp({
        text: I18N.ConfirmArchivesDeletion,
        icon: "warning",
        showCancelButton: true,
        focusConfirm: false,
        confirmButtonText: I18N.ConfirmYes,
        reverseButtons: true,
        confirmButtonColor: "#d33",
    }).then((result) => {
        if (result.isConfirmed) {
            $(".dupe-group tr[data-id]").has(".form-check-input:checked").each((_, row) => {
                Server.deleteArchive(row.dataset.id, () => Duplicates.removeRows($(row)));
            });
        }
    });
};

/**
 * Shows the clicked archive next to the parent it's contained in: every page of it in reading order,
 * each next to its match in the parent, or next to an empty box when it has none.
 */
Duplicates.comparePair = function (event) {
    const row = $(event.currentTarget).closest("tr");
    const [a, b] = [row, row.siblings(".dupe-parent-row")].map((r) => ({ id: r.attr("data-id"), title: r.find("a").attr("title") }));

    Promise.all([
        Server.callAPISilent(`/duplicates/compare?a=${a.id}&b=${b.id}`, "GET"),
        Server.callAPISilent(`/api/archives/${a.id}/files`, "GET"),
        Server.callAPISilent(`/api/archives/${b.id}/files`, "GET"),
    ]).then(([relation, filesA, filesB]) => {
        // Page of the archive => its matches in the parent
        const matches = new Map();
        relation.pairs.forEach(([pageA, pageB]) => matches.set(pageA, [...(matches.get(pageA) ?? []), pageB]));

        // The page URLs from the server already include the base URL
        const figure = (pages, n) => `<figure><img loading="lazy" src="${pages[n - 1]}"><figcaption>${I18N.DupePage(n)}</figcaption></figure>`;
        const notFound = `<figure class="dupe-not-found"><figcaption>${I18N.DupeNotInArchive}</figcaption></figure>`;

        let html = `<div class="dupe-compare"><b>${LRR.encodeHTML(a.title)}</b><b>${LRR.encodeHTML(b.title)}</b>`;
        filesA.pages.forEach((_, i) => {
            (matches.get(i + 1) ?? [null]).forEach((pageB) => {
                html += figure(filesA.pages, i + 1) + (pageB === null ? notFound : figure(filesB.pages, pageB));
            });
        });
        html += "</div>";

        LRR.showPopUp({ html, width: "90%", showCloseButton: true, showConfirmButton: false });
    }).catch((error) => LRR.showErrorToast(I18N.GenericReponseError, error));
};

jQuery(() => {
    Duplicates.initializeAll();
});
