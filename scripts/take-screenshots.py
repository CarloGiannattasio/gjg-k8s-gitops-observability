"""Takes the pictures for take-screenshots.sh, which runs it once for each UI.

Usage: take-screenshots.py grafana
       take-screenshots.py argocd APPLICATION...

The admin password comes from standard input. It is only used to log in, and no error
message repeats it. A picture is taken once the page shows everything it should. The
same check first has to reject a login page, so a mistake in it can't go unnoticed.
"""

import json
import sys
import time
from pathlib import Path

from playwright.sync_api import Error, sync_playwright

REPOSITORY = Path(__file__).resolve().parent.parent
IMAGES = REPOSITORY / "docs" / "screenshots"

GRAFANA = "http://localhost:3000"
DASHBOARD = json.loads((REPOSITORY / "charts/observability/dashboards/sample-app.json").read_text())
# What the earlier checks sent requests to.
ROUTES = ["/items/{item_id}", "/fail", "/slow"]

ARGOCD = "http://localhost:8080"
# Collapses the menu and the filters, which would take up a third of the picture.
ARGOCD_PREFERENCES = {"version": 5, "hideSidebar": True, "appList": {"hideFilters": True}}


def dashboard_problems(page):
    problems = []
    if not page.get_by_text(DASHBOARD["title"], exact=True).first.is_visible():
        problems.append(f"the title {DASHBOARD['title']} is missing")
    if page.get_by_test_id("data-testid Panel status error").count():
        problems.append("a panel reports an error")
    for title in (panel["title"] for panel in DASHBOARD["panels"]):
        panel = page.get_by_test_id(f"data-testid Panel header {title}")
        if panel.get_by_text("No data").count():
            problems.append(f"{title} has no data")
        elif not panel.locator("canvas").count():
            problems.append(f"{title} has no graph")
        # The legend lists the routes that Grafana got data for.
        for route in ROUTES:
            if not panel.get_by_text(route, exact=True).count():
                problems.append(f"{title} doesn't show {route}")
    return problems


def list_problems(page, applications):
    problems = []
    for name in applications:
        tile = page.locator(".applications-list__entry").filter(
            has=page.locator(f'.applications-list__title:text-is("{name}")')
        )
        states = " ".join(tile.locator('[qe-id="applications-tiles-health-status"]').all_inner_texts()).split()
        if states != ["Healthy", "Synced"]:
            problems.append(f"{name} is {' '.join(states) or 'missing'}")
    return problems


def tree_problems(page, applications):
    problems = []
    for name in applications:
        node = page.locator(".application-resource-tree__node--application").filter(
            has=page.locator(f'.application-resource-tree__node-title:text-is("{name}")')
        )
        for state in ["Healthy", "Synced"]:
            # A health message can follow the state.
            if node.locator(f'[title^="{state}"]').count() != 1:
                problems.append(f"{name} isn't shown as {state}")
    return problems


def check(page, find_problems):
    try:
        problems = find_problems(page)
        if page.locator('[role="dialog"]:visible').count():
            problems.append("a dialog covers the page")
        return problems
    except Error:
        # Reading the page fails while it is being replaced by another one.
        return ["the page is still loading"]


def expect_rejection(page, url, sign, find_problems):
    """Opens a page that must not be published, and makes sure that the check says so."""
    page.goto(url)
    page.locator(sign).first.wait_for()
    problems = check(page, find_problems)
    if not problems:
        sys.exit(f"::error::The check accepts {url}, although it shows {sign}")
    print(f"OK: a page with {sign} is rejected, because {problems[0]}")


def take(page, url, find_problems, name, part=None):
    page.goto(url)
    deadline = time.monotonic() + 60
    while problems := check(page, find_problems):
        if time.monotonic() > deadline:
            sys.exit(f"::error::Can't take {name}, because {'; '.join(problems)}. The page is '{page.title()}'")
        page.wait_for_timeout(1000)
    # Lets the graphs and icons finish drawing.
    page.wait_for_timeout(2000)
    IMAGES.mkdir(parents=True, exist_ok=True)
    image = IMAGES / name
    # Without a part, the whole window.
    (page.locator(part) if part else page).screenshot(path=image)
    print(f"OK: {name} shows everything it should, and has {image.stat().st_size // 1024} KB")


def log_in(context, url, login):
    # Without the login form, no picture or error message can contain the password.
    try:
        response = context.request.post(url, data=login)
    except Error:
        sys.exit(f"::error::Can't reach {url}")
    if not response.ok:
        sys.exit(f"::error::{url} refused the login with status {response.status}")


def take_grafana(new_context, password):
    dashboard = f"{GRAFANA}/d/{DASHBOARD['uid']}"
    expect_rejection(new_context(1180, 500).new_page(), dashboard, "input[type=password]", dashboard_problems)

    context = new_context(1180, 500)
    log_in(context, f"{GRAFANA}/login", {"user": "admin", "password": password})
    page = context.new_page()
    # Prometheus keeps metrics for one day, so there is nothing this old.
    expect_rejection(page, f"{dashboard}?from=now-3d&to=now-2d", "text=No data", dashboard_problems)
    take(page, f"{dashboard}?from=now-15m&to=now", dashboard_problems, "grafana-dashboard.png")


def take_argocd(new_context, password, applications):
    # The root is only Synced when all the others exist, so nothing can be left out.
    if "root" not in applications:
        sys.exit("::error::The root Application isn't in the list")

    def all_in_list(page):
        return list_problems(page, applications)

    def all_in_tree(page):
        return tree_problems(page, applications)

    overview = f"{ARGOCD}/applications?view=tiles"
    root = f"{ARGOCD}/applications/argocd/root?view=tree"
    logged_out = new_context(1400, 940).new_page()
    expect_rejection(logged_out, overview, "input[type=password]", all_in_list)
    expect_rejection(logged_out, root, "input[type=password]", all_in_tree)

    context = new_context(1400, 940)
    context.add_init_script(
        f"localStorage.setItem('view_preferences', {json.dumps(json.dumps(ARGOCD_PREFERENCES))})"
    )
    log_in(context, f"{ARGOCD}/api/v1/session", {"username": "admin", "password": password})
    page = context.new_page()
    take(page, overview, all_in_list, "argocd-applications.png")
    # TRIAL
    page.set_viewport_size({"width": 1180, "height": 700})
    page.goto(f"{ARGOCD}/applications?view=list")
    page.wait_for_timeout(5000)
    page.screenshot(path=IMAGES / "trial-list.png")
    # Only the tree, because the header shows the email address of the latest commit's author.
    take(page, root, all_in_tree, "argocd-root.png", part=".application-details__tree")


def main():
    ui, *applications = sys.argv[1:]
    password = sys.stdin.read().strip()
    with sync_playwright() as playwright:
        browser = playwright.chromium.launch()

        # Two pixels for each point keep the text sharp.
        def new_context(width, height):
            return browser.new_context(viewport={"width": width, "height": height}, device_scale_factor=2)

        if ui == "grafana":
            take_grafana(new_context, password)
        else:
            take_argocd(new_context, password, applications)
        browser.close()


main()
