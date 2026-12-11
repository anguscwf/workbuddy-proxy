import base64
import json
import subprocess
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock

from tests.test_compatibility import CompatibilityTester, Status


ROOT = Path(__file__).resolve().parent.parent
SOURCE = (ROOT / "start-wb-debug.bat").read_text(encoding="utf-8")
SOCKET = "ws://127.0.0.1:9222/devtools/page/synthetic"
TARGET_CASES = [
    ({"type": "page", "url": "file:///C:/WorkBuddy/workbench/workbench.html", "webSocketDebuggerUrl": SOCKET}, True),
    ({"type": "page", "url": "file:///C:/Users/Test/WorkBuddy/resources/app.asar/renderer/index.html", "webSocketDebuggerUrl": SOCKET}, True),
    ({"type": "page", "url": "file:///C:/Program%20Files/WORKBUDDY/resources/app.asar/renderer/index.html?view=main#window", "webSocketDebuggerUrl": SOCKET}, True),
    ({"type": "page", "url": "file:///C:/OtherApp/resources/app.asar/renderer/index.html", "webSocketDebuggerUrl": SOCKET}, False),
    ({"type": "page", "url": "https://example.invalid/WorkBuddy/resources/app.asar/renderer/index.html", "webSocketDebuggerUrl": SOCKET}, False),
    ({"type": "page", "url": "file://server/WorkBuddy/resources/app.asar/renderer/index.html", "webSocketDebuggerUrl": SOCKET}, False),
    ({"type": "page", "url": "file:///C:/WorkBuddy/resources/app.asar/renderer/index.html.extra", "webSocketDebuggerUrl": SOCKET}, False),
    ({"type": "page", "url": "file:///C:/WorkBuddy/resources/app.asar/renderer/index.html%3Fview=main", "webSocketDebuggerUrl": SOCKET}, False),
    ({"type": "worker", "url": "file:///C:/WorkBuddy/resources/app.asar/renderer/index.html", "webSocketDebuggerUrl": SOCKET}, False),
    ({"type": "page", "url": "file:///C:/WorkBuddy/resources/app.asar/renderer/index.html"}, False),
    ({"type": "page", "url": "about:blank", "title": "WorkBuddy", "webSocketDebuggerUrl": SOCKET}, False),
]


@unittest.skipUnless(sys.platform == "win32", "Windows launcher predicate")
class LauncherTargetTests(unittest.TestCase):
    def test_actual_launcher_predicate_accepts_both_workbuddy_layouts_and_rejects_unrelated_pages(self):
        # Execute only the target predicate, with synthetic inputs. Do not run
        # the launcher, its network probe or any process-management command.
        line = next(line for line in SOURCE.splitlines() if "function Test-WorkBuddyTarget" in line)
        predicate = line.split('-Command "', 1)[1].split("$targets=Invoke-RestMethod", 1)[0]
        encoded = base64.b64encode(json.dumps([case[0] for case in TARGET_CASES]).encode()).decode()
        script = predicate + (
            "$cases=ConvertFrom-Json ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('"
            + encoded + "'))); foreach($case in $cases){ Test-WorkBuddyTarget $case }"
        )
        result = subprocess.run(
            ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script],
            capture_output=True, text=True, timeout=10, check=True,
            creationflags=subprocess.CREATE_NO_WINDOW,
        )
        actual = [line.strip().lower() == "true" for line in result.stdout.splitlines()]
        self.assertEqual(actual, [case[1] for case in TARGET_CASES])


class LauncherSafetyTests(unittest.TestCase):
    def test_running_workbuddy_and_occupied_ports_are_rejected_before_launch(self):
        launch = SOURCE.index('start "" "%WB_BIN%"')
        running = SOURCE.index("if defined WB_RUNNING (")
        occupied = SOURCE.index("netstat -ano -p TCP")
        self.assertLess(running, launch)
        self.assertLess(occupied, launch)
        self.assertIn("exit /b 2", SOURCE[running:occupied])
        self.assertIn("exit /b 3", SOURCE[occupied:SOURCE.index('set "WB_BIN="')])
        self.assertNotRegex(SOURCE.lower(), r"\b(?:taskkill|stop-process|stop-service|terminateprocess)\b")

    def test_cdp_remains_loopback_and_requires_the_listener_to_belong_to_workbuddy(self):
        self.assertIn("--remote-debugging-address=127.0.0.1", SOURCE)
        self.assertIn("http://127.0.0.1:%WB_CDP_PORT%/json", SOURCE)
        check = SOURCE[SOURCE.index("\n:check_cdp\n"):]
        self.assertIn("Get-NetTCPConnection -State Listen -LocalPort %WB_CDP_PORT%", check)
        self.assertIn("Get-Process -Id $listener.OwningProcess", check)
        self.assertIn("$process.ProcessName -like 'WorkBuddy*'", check)
        self.assertIn("if($hasTarget -and $owned)", check)


class CompatibilityTargetTests(unittest.IsolatedAsyncioTestCase):
    async def test_compatibility_probe_uses_both_layouts_without_accepting_unrelated_pages(self):
        for target, expected in TARGET_CASES:
            with self.subTest(url=target["url"], target_type=target["type"]):
                tester = CompatibilityTester(skip_api=True)
                response = SimpleNamespace(json=lambda: [target])
                tester.http_client = SimpleNamespace(get=AsyncMock(return_value=response))
                await tester.test_cdp_connection()
                self.assertEqual(len(tester.results), 1)
                self.assertEqual(tester.results[0].status, Status.PASS if expected else Status.FAIL)
                self.assertEqual(tester.results[0].details["workbuddy_found"], expected)


if __name__ == "__main__":
    unittest.main()
