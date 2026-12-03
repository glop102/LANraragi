/**
 * Duplicate Operations
 */
import * as LRR from "./mod/common.js";
import * as Server from "./mod/server.js";
import I18N from "i18n";

const Duplicates = {};

Duplicates.dt = {};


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
    Duplicates.initializeDataTable();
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

Duplicates.drawCallbackDataTable = function (settings) {
    var groupColumn = 0;
    var api = this.api();
    var rows = api.rows({ page: "current" }).nodes();
    var lastGroup = null;

    // Iterate over the data once to insert group rows at end of each group
    api.column(groupColumn, { page: "current" })
        .data()
        .each(function (group, i) {
            if (lastGroup && lastGroup !== group) {
                $(rows).eq(i).before(
                    `<tr class="separator"><td colspan="10" style="padding: 0px;"></td></tr>`
                );
            }
            lastGroup = group;
        });
};

Duplicates.initializeDataTable = function () {

    // Classes for even/odd lines
    $.fn.dataTableExt.oStdClasses.sStripeOdd = "gtr0";
    $.fn.dataTableExt.oStdClasses.sStripeEven = "gtr1";

    Duplicates.dt = $("#ds").DataTable({
        dom: `<"table-control-wrapper" <"search-box" f><"length-box" l>><t><p>`,
        // avoid sorting columns as it messes with the grouping
        columns: [
            { title: "Group-Key", visible: false },
            { title: "", orderable: false, width: "20px" },
            { title: "Title", orderable: false },
            { title: "Pages", orderable: false, width: "52px" },
            { title: "Filename", orderable: false },
            { title: "Filesize", orderable: false },
            { title: "Date", orderable: false },
            { title: "Tags", orderable: false },
            { title: "Action", orderable: false }
        ],
        order: [[0, "asc"]],
        autoWidth: false,
        pageLength: 10,
        deferRender: true,
        drawCallback: Duplicates.drawCallbackDataTable
    });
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

    $(".duplicate-group").each((_, group) => {
        // Find all rows of a group
        var groupRow = $(group);
        var rowsInGroup = groupRow.add(groupRow.nextUntil(".separator"));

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
 * @param {string} action "not-duplicate" to mark, "not-duplicate/undo" to undo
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
    const id = row.attr("data-id");

    // The rows of its group, on every page of the table
    const key = Duplicates.dt.row(row).data()[0];
    const group = Duplicates.dt.rows((_, data) => data[0] === key);
    const others = group.nodes().toArray().map((other) => other.dataset.id).filter((other) => other !== id);

    Duplicates.postMark("not-duplicate", id, others, () => {
        // The archive leaves its group. If that leaves a single archive, the group goes
        (others.length > 1 ? Duplicates.dt.row(row) : group).remove().draw(false);
    });
};

Duplicates.undoMark = function (event) {
    const { kind, a, b } = event.currentTarget.dataset;
    // Undoing can join groups again, which only the server can work out
    Duplicates.postMark(`${kind}/undo`, a, [b], () => window.location.reload());
};

Duplicates.deleteArchive = function (event) {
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
            let archiveId = $(event.currentTarget).attr("data-id");
            Server.deleteArchive(archiveId, () => { Duplicates.dt.row($(event.currentTarget).parents("tr")).remove().draw(); });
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
            $("table tbody tr").each(function () {
                const row = $(this);
                const isChecked = row.find(".form-check-input").is(":checked");
                const dataId = row.find(".delete-archive").attr("data-id");

                if (isChecked && dataId) {
                    Server.deleteArchive(dataId, () => { Duplicates.dt.row(row).remove().draw(); });
                }
            });
        }
    });
};

jQuery(() => {
    Duplicates.initializeAll();
});
