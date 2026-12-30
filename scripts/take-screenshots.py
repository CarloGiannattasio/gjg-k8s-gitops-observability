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

# Narrow enough for the text to stay readable in the README.
WIDTH = 1180

GRAFANA = "http://localhost:3000"
DASHBOARD = json.loads((REPOSITORY / "charts/observability/dashboards/sample-app.json").read_text())
# What the earlier checks sent requests to.
ROUTES = ["/items/{item_id}", "/fail", "/slow"]

ARGOCD = "http://localhost:8080"
# Collapses the menu and the filters, to leave more room for the applications.
ARGOCD_PREFERENCES = {"version": 5, "hideSidebar": True, "appList": {"hideFilters": True}}


def is_cut_off(page, item):
    box = item.bounding_box()
    return box is None or box["y"] + box["height"] > page.viewport_size["height"]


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
        elif is_cut_off(page, panel):
            problems.append(f"{title} doesn't fit in the window")
        # The legend lists the routes that Grafana got data for.
        for route in ROUTES:
            if not panel.get_by_text(route, exact=True).count():
                problems.append(f"{title} doesn't show {route}")
    return problems


def application_problems(page, applications, item_class, name_class):
    problems = []
    for name in applications:
        item = page.locator(item_class).filter(has=page.locator(f'{name_class}:text-is("{name}")'))
        if item.count() != 1:
            problems.append(f"{name} is missing")
            continue
        # The icons have these titles. A message can follow the state.
        for state in ["Healthy", "Synced"]:
            if not item.locator(f'[title^="{state}"]').count():
                problems.append(f"{name} isn't {state}")
        if is_cut_off(page, item):
            problems.append(f"{name} doesn't fit in the window")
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


def take(page, url, find_problems, name, height, part=None):
    page.set_viewport_size({"width": WIDTH, "height": height})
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
    expect_rejection(new_context().new_page(), dashboard, "input[type=password]", dashboard_problems)

    context = new_context()
    log_in(context, f"{GRAFANA}/login", {"user": "admin", "password": password})
    page = context.new_page()
    # Prometheus keeps metrics for one day, so there is nothing this old.
    expect_rejection(page, f"{dashboard}?from=now-3d&to=now-2d", "text=No data", dashboard_problems)
    take(page, f"{dashboard}?from=now-15m&to=now", dashboard_problems, "grafana-dashboard.png", height=500)


def take_argocd(new_context, password, applications):
    # The root is only Synced when all the others exist, so nothing can be left out.
    if "root" not in applications:
        sys.exit("::error::The root Application isn't in the list")

    def list_problems(page):
        return application_problems(
            page, applications, ".applications-list__entry", ".applications-list__table-row-name"
        )

    def tree_problems(page):
        return application_problems(
            page, applications, ".application-resource-tree__node--application", ".application-resource-tree__node-title"
        )

    overview = f"{ARGOCD}/applications?view=list"
    root = f"{ARGOCD}/applications/argocd/root?view=tree"
    logged_out = new_context().new_page()
    expect_rejection(logged_out, overview, "input[type=password]", list_problems)
    expect_rejection(logged_out, root, "input[type=password]", tree_problems)

    context = new_context()
    context.add_init_script(
        f"localStorage.setItem('view_preferences', {json.dumps(json.dumps(ARGOCD_PREFERENCES))})"
    )
    log_in(context, f"{ARGOCD}/api/v1/session", {"username": "admin", "password": password})
    page = context.new_page()
    take(page, overview, list_problems, "argocd-applications.png", height=520)
    # Only the tree, because the header shows the email address of the latest commit's author.
    take(page, root, tree_problems, "argocd-root.png", height=800, part=".application-details__tree")


def main():
    ui, *applications = sys.argv[1:]
    password = sys.stdin.read().strip()
    with sync_playwright() as playwright:
        browser = playwright.chromium.launch()

        # Two pixels for each point keep the text sharp.
        def new_context():
            return browser.new_context(viewport={"width": WIDTH, "height": 800}, device_scale_factor=2)

        if ui == "grafana":
            take_grafana(new_context, password)
        else:
            take_argocd(new_context, password, applications)
        browser.close()


main()
