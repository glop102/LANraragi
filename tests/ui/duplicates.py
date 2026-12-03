"""Browser test for the duplicate detection page.

Usage: duplicates.py <base url> <screenshot dir> scan|results

The base URL can include a path, for a server behind a reverse proxy with base_url_path set.

  scan     log in, start a scan from the page, follow its progress until results show up
  results  check the result tabs, compare view, ignoring pairs (not duplicate / not contained) and deleting (deletes archives)

Runs against any LANraragi server with a fresh database, the default password and the archives
from tests/ui/make-fixtures.pl as its only content. For example:

  perl tests/ui/make-fixtures.pl /tmp/lrr-fixtures
  LRR_DATA_DIRECTORY=/tmp/lrr-fixtures npm start      # with Redis running and an empty database
  pip install playwright && playwright install chromium
  python3 tests/ui/duplicates.py http://localhost:3000 /tmp/shots scan
  python3 tests/ui/duplicates.py http://localhost:3000 /tmp/shots results
"""

import re
import sys
from urllib.parse import urlsplit

from playwright.sync_api import Page, sync_playwright

BASE, SHOTS, PHASE = sys.argv[1].rstrip("/"), sys.argv[2], sys.argv[3]
ORIGIN = "{0.scheme}://{0.netloc}".format(urlsplit(BASE))
TABS = ("duplicates", "contained")


def shot(page: Page, name: str) -> None:
    page.screenshot(path=f"{SHOTS}/{name}.png", full_page=True)


def tab_counts(page: Page) -> dict[str, int]:
    """The number of results each tab shows in its label, like "Contained (3)\""""
    return {tab: int(re.search(r"\((\d+)\)", page.inner_text(f".dupe-tab[href$='tab={tab}']")).group(1)) for tab in TABS}


def shown_tab(page: Page) -> str:
    return page.get_attribute(".dupe-tab.active", "href").split("tab=")[1]


def open_tab(page: Page, tab: str) -> None:
    page.goto(f"{BASE}/duplicates?tab={tab}")


def confirm(page: Page) -> None:
    page.click(".swal2-confirm")
    page.locator(".swal2-container").wait_for(state="detached")


def row(page: Page, title: str):
    """The row of an archive in the duplicate groups"""
    return page.locator(".dupe-group tbody tr", has=page.locator(f'a[title="{title}"]'))


def group(page: Page, title: str):
    """The duplicate group an archive is in"""
    return page.locator(".dupe-group", has=page.locator(f'a[title="{title}"]'))


def parent(page: Page, title: str):
    """The block of a proposed parent on the Contained tab"""
    return page.locator(".dupe-group", has=page.locator(f'.dupe-parent-row a[title="{title}"]'))


def striped(group) -> bool:
    """Whether a group's rows still alternate gtr0, gtr1, … from the top"""
    classes = group.locator("tbody tr").evaluate_all("rows => rows.map(r => r.className)")
    return classes == [f"gtr{i % 2}" for i in range(len(classes))]


def mark_page(page: Page) -> None:
    """Leave a marker that a reload would wipe, to check that actions don't reload the page"""
    page.evaluate("window.notReloaded = true")


def not_reloaded(page: Page) -> bool:
    return page.evaluate("window.notReloaded === true")


def check(condition: bool, message: str) -> None:
    print(("ok   " if condition else "FAIL ") + message, flush=True)
    if not condition:
        raise AssertionError(message)


def scan(page: Page) -> None:
    page.goto(f"{BASE}/duplicates")
    check(page.is_visible(".find-duplicates"), "start page shows the search button")
    check(page.input_value("#dupe-threshold") == "6" and page.input_value("#dupe-coverage") == "80", "default settings")

    progress = set()
    page.click(".find-duplicates")
    # Collect the progress lines until the page reloads with results
    while not page.locator(".clear-duplicates").count():
        try:
            text = page.inner_text("#dupe-progress-text", timeout=1000)
            if text:
                progress.add(text)
        except Exception:
            pass  # the page is reloading
        page.wait_for_timeout(200)
    print("progress lines seen:", sorted(progress), flush=True)
    check(len(progress) > 0, "progress was shown while scanning")
    check(any("Reading pages" in line or "Waiting" in line or "Comparing" in line for line in progress), "progress text is readable")
    shot(page, "01-scan-done")


def results(page: Page) -> None:
    page.goto(f"{BASE}/duplicates")
    summary = page.inner_text("#last-scan")
    check("13 newly read, 0 failed, 0 with no usable pages." in summary, "summary counts the archives read")
    check(tab_counts(page) == {"duplicates": 2, "contained": 3}, "tab counts")
    check(shown_tab(page) == "duplicates", "the first tab with results is shown")

    # Each tab is its own page load, holding only its own results
    for tab in TABS:
        with page.expect_navigation():
            page.click(f".dupe-tab[href$='tab={tab}']")
        check(shown_tab(page) == tab and page.url.endswith(f"tab={tab}"), f"{tab} tab loads on its own")
        check("Unrelated Book" not in page.content() and "Same Cover Only" not in page.content(), f"unrelated archives aren't in the {tab} tab")
        shot(page, f"02-tab-{tab}")

    # Contents
    open_tab(page, "duplicates")
    check(page.locator(".dupe-group").count() == 2, "one table per duplicate group")
    check(group(page, "Series Vol.1").locator("tbody tr").count() == 2, "duplicate group lists both copies of the volume")
    check(group(page, "Chain A").locator("tbody tr").count() == 5, "the chain is one group")
    check(page.inner_text(".dupe-group th.dupe-check >> nth=0") == "Delete", "the checkboxes are labelled as deleting")

    open_tab(page, "contained")
    chapters = parent(page, "Series Vol.1").locator(".dupe-child")
    check(chapters.count() == 2, "both chapters are listed under the volume")
    check("20 of 20" in chapters.nth(0).inner_text() and "15 of 15" in chapters.nth(1).inner_text(), "with how many of their pages are in it")
    check(parent(page, "Monthly Anthology").locator(".dupe-child").count() == 1, "the chapter is found in the anthology too")

    # Compare view loads both sides' pages
    open_tab(page, "contained")
    page.locator(".dupe-child", has_text="Series Ch.1").first.locator(".compare-pair").click()
    page.wait_for_selector(".dupe-compare img")
    images = page.locator(".dupe-compare img")
    count = images.count()
    check(count >= 30 and count % 2 == 0, f"compare view lists matching pages side by side ({count} images)")

    # Pages load lazily: the first pair right away, the last one once scrolled into view
    loaded = "([a, b]) => [a, b].every(i => i.complete && i.naturalWidth > 0)"
    page.wait_for_function(f"({loaded})([...document.querySelectorAll('.dupe-compare img')].slice(0, 2))")
    check(True, "first pair of pages loaded")
    # The popup zooms in when it opens, so measure once its animation is over
    page.wait_for_function("() => document.getAnimations().every(a => a.playState !== 'running')")
    first, second = images.nth(0).bounding_box(), images.nth(1).bounding_box()
    check(abs(first["y"] - second["y"]) < 1 and abs(first["height"] - second["height"]) < 1, "pages of a pair line up")
    shot(page, "03-compare")
    images.nth(count - 1).scroll_into_view_if_needed()
    page.wait_for_function(f"({loaded})([...document.querySelectorAll('.dupe-compare img')].slice(-2))")
    check(True, "last pair of pages loads after scrolling")
    page.keyboard.press("Escape")

    # Not Contained: the row leaves the list without a reload. The archive is still listed under its other
    # parents; a parent left without contained archives goes.
    open_tab(page, "contained")
    mark_page(page)
    parent(page, "Monthly Anthology").locator(".not-contained").click()
    parent(page, "Monthly Anthology").wait_for(state="detached")
    check(not_reloaded(page), "a parent left without contained archives goes, without a reload")
    child = parent(page, "Series Vol.1").locator(".dupe-child", has_text="Series Ch.1")
    child.locator(".not-contained").click()
    child.wait_for(state="detached")
    check(page.locator(".dupe-child", has_text="Series Ch.1").count() == 1, "the archive is still listed under its other parent")
    check(not_reloaded(page), "both pairs ignored without a reload")

    # The ignored pairs are listed, collapsed, at the top of both tabs on the next page load
    page.reload()
    check("2 ignored pair(s)" in page.inner_text(".dupe-ignored summary"), "both pairs listed on the next page load")
    open_tab(page, "duplicates")
    check("2 ignored pair(s)" in page.inner_text(".dupe-ignored summary"), "and on the other tab")
    open_tab(page, "contained")
    for left in (1, 0):
        page.click(".dupe-ignored summary")
        shot(page, "04-ignored")
        with page.expect_navigation():
            page.locator(".undo-ignore").first.click()
        check(page.locator(".undo-ignore").count() == left, f"undo reloads, {left} ignored pair(s) left")
    check(parent(page, "Monthly Anthology").count() == 1, "undone pairs show up again without a scan")

    # Duplicate groups update in place: an archive leaving a group removes its row, and the group goes once a
    # single archive is left. The others stay together until a reload, even if they're no longer linked
    open_tab(page, "duplicates")
    mark_page(page)
    row(page, "Chain A").locator(".not-duplicate").click()
    row(page, "Chain A").wait_for(state="detached")
    chain = group(page, "Chain B")
    check(chain.locator("tbody tr").count() == 4, "the rest of the group stays")
    check(striped(chain), "the rows left are striped again")
    check(not_reloaded(page), "the archive's pairs with each of the others are ignored, without a reload")

    row(page, "Chain C").locator(".delete-archive").click()
    confirm(page)
    row(page, "Chain C").wait_for(state="detached")
    check(chain.locator("tbody tr").count() == 3 and not_reloaded(page), "deleting the link between two halves keeps the others together until a reload")
    check(striped(chain), "and are striped again")
    shot(page, "05-group-after-delete")

    page.reload()
    check(group(page, "Chain B").count() == 0 and group(page, "Chain D").locator("tbody tr").count() == 2, "reloading regroups what's left")
    ignored = page.locator(".dupe-ignored tr")
    check(ignored.filter(has_text="Chain A").count() > 0 and ignored.filter(has_text="Chain C").count() == 0, "pairs ignored with a deleted archive are forgotten")
    mark_page(page)

    row(page, "Chain D").locator(".form-check-input").check()
    page.click(".delete-selected")
    confirm(page)
    group(page, "Chain E").wait_for(state="detached")
    check(page.locator(".dupe-group").count() == 1 and not_reloaded(page), "a group left with one archive is hidden")

    # A keep rule ticks every archive but the one it keeps, and Mass Delete deletes what's ticked
    page.select_option("#duplicate-select", "less-size")
    ticked = [r.get_attribute("data-id") for r in page.locator(".dupe-group tbody tr").all() if r.locator(".form-check-input").is_checked()]
    check(ticked == [row(page, "Series Vol.1 (rescan)").get_attribute("data-id")], "keeping the largest ticks the smaller copy")
    page.click(".delete-selected")
    confirm(page)
    page.locator(".dupe-group").wait_for(state="detached")
    check(not_reloaded(page), "mass delete removes the group, without a reload")


with sync_playwright() as p:
    browser = p.chromium.launch()
    page = browser.new_page(viewport={"width": 1400, "height": 1000})
    errors = []
    page.on("pageerror", lambda e: errors.append(str(e)))
    # The test network has no internet access. Requests to other hosts (like the library page's update check
    # against api.github.com) are blocked on purpose and only reported. Requests to this server outside
    # the base URL path go through, so a link missing the path fails like any other broken request.
    def block_outside(route):
        print(f"blocked outside request: {route.request.url}", flush=True)
        route.abort("blockedbyclient")

    page.route(lambda url: not url.startswith(ORIGIN + "/") and not url.startswith(("blob:", "data:")), block_outside)

    # Console messages for failed loads don't say which URL failed, so failed requests are recorded instead.
    # ERR_ABORTED means the load was cancelled (the page navigated away), not that it failed.
    page.on("console", lambda m: m.type == "error" and not m.text.startswith("Failed to load resource") and errors.append(m.text))
    page.on(
        "requestfailed",
        lambda r: not (r.failure or "").startswith(("net::ERR_ABORTED", "net::ERR_BLOCKED_BY_CLIENT"))
        and errors.append(f"{r.url} failed to load: {r.failure}"),
    )
    page.on("response", lambda r: r.status >= 400 and errors.append(f"{r.url} returned HTTP {r.status}"))
    page.set_default_timeout(30000)

    page.goto(f"{BASE}/login")
    page.fill("input[type=password]", "kamimamita")
    with page.expect_navigation():
        page.keyboard.press("Enter")

    {"scan": scan, "results": results}[PHASE](page)

    check(not errors, f"no JavaScript errors ({errors})")
    browser.close()
