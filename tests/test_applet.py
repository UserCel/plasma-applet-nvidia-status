#!/usr/bin/env python3
import json
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
MAIN_QML = REPO_ROOT / "package" / "contents" / "ui" / "main.qml"
CONFIG_QML = REPO_ROOT / "package" / "contents" / "ui" / "config" / "configGeneral.qml"
METADATA_JSON = REPO_ROOT / "package" / "metadata.json"


def extract_js_function(qml_text: str, func_name: str) -> str:
    """
    Extract a JavaScript function from QML source using a lexical state machine
    that skips braces inside single/double/template strings, single/multi-line
    comments, and regular expression literals (such as /\\d{4}/).
    """
    pattern = re.compile(rf"\bfunction\s+{re.escape(func_name)}\s*\([^)]*\)\s*\{{")
    match = pattern.search(qml_text)
    if not match:
        raise ValueError(f"Function {func_name} not found")
    start = match.start()
    brace_idx = match.end() - 1
    depth = 0
    i = brace_idx
    n = len(qml_text)
    prev_sig_char = "{"

    while i < n:
        ch = qml_text[i]
        nxt = qml_text[i + 1] if i + 1 < n else ""

        # 1. Single-line comment //
        if ch == "/" and nxt == "/":
            i += 2
            while i < n and qml_text[i] != "\n":
                i += 1
            continue

        # 2. Multi-line comment /* ... */
        if ch == "/" and nxt == "*":
            i += 2
            while i + 1 < n and not (qml_text[i] == "*" and qml_text[i + 1] == "/"):
                i += 1
            i += 2
            continue

        # 3. String or template literals ('...', "...", `...`)
        if ch in ("'", '"', "`"):
            quote = ch
            i += 1
            while i < n:
                if qml_text[i] == "\\":
                    i += 2
                    continue
                if qml_text[i] == quote:
                    i += 1
                    break
                i += 1
            prev_sig_char = quote
            continue

        # 4. Regex literal /.../
        if ch == "/" and prev_sig_char in ("(", ",", "=", ":", "[", "!", "&", "|", "?", "{", "}", ";", "\n"):
            i += 1
            in_char_class = False
            while i < n:
                if qml_text[i] == "\\":
                    i += 2
                    continue
                if qml_text[i] == "[":
                    in_char_class = True
                elif qml_text[i] == "]":
                    in_char_class = False
                elif qml_text[i] == "/" and not in_char_class:
                    i += 1
                    while i < n and qml_text[i].isalpha():
                        i += 1
                    break
                i += 1
            prev_sig_char = "/"
            continue

        # 5. Structural braces
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return qml_text[start : i + 1]

        if not ch.isspace():
            prev_sig_char = ch
        i += 1

    raise ValueError(f"Unbalanced braces in function {func_name}")


class TestNvidiaStatusApplet(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.main_qml_text = MAIN_QML.read_text(encoding="utf-8")
        cls.config_qml_text = CONFIG_QML.read_text(encoding="utf-8")

    def run_node_json(self, js_code: str):
        env = os.environ.copy()
        user = os.environ.get("USER", os.environ.get("USERNAME", "ido"))
        local_bin_var = f"/var/home/{user}/.local/bin"
        local_bin_home = str(Path.home() / ".local" / "bin")
        env["PATH"] = f"{local_bin_var}:{local_bin_home}:{env.get('PATH', '')}"
        res = subprocess.run(
            ["node", "-e", js_code],
            capture_output=True,
            text=True,
            env=env,
            check=True,
        )
        return json.loads(res.stdout.strip())

    # =========================================================================
    # Tokenizer, Metadata & QML Synchronization Tests
    # =========================================================================

    def test_extract_js_function_tokenizer_handles_braces_in_strings_and_regex(self):
        """Ensure extract_js_function ignores unbalanced braces in regexes, strings, and comments."""
        sample_qml = r"""
        function trickyFunction(x) {
            // Unbalanced brace in comment: {
            /* Another unbalanced brace: }}} */
            const re = /^([0-9a-f]{4,8}:[0-9a-f]{2})$/;
            const str = "unbalanced } in string {";
            return re.test(x) ? str : "";
        }
        """
        extracted = extract_js_function(sample_qml, "trickyFunction")
        res = self.run_node_json(
            f"""
            {extracted}
            console.log(JSON.stringify({{
                matched: trickyFunction("0000:02"),
                unmatched: trickyFunction("invalid")
            }}));
            """
        )
        self.assertEqual(res["matched"], "unbalanced } in string {")
        self.assertEqual(res["unmatched"], "")

    def test_single_config_qml_file(self):
        """Ensure only ui/config/configGeneral.qml exists (no duplicate copy)."""
        self.assertTrue(CONFIG_QML.exists())
        self.assertFalse((REPO_ROOT / "package" / "contents" / "ui" / "configGeneral.qml").exists())

    def test_metadata_json_valid(self):
        """Ensure metadata.json is well-formed with a valid semantic version."""
        data = json.loads(METADATA_JSON.read_text(encoding="utf-8"))
        version = data["KPlugin"]["Version"]
        self.assertRegex(version, r"^\d+\.\d+\.\d+(-[a-zA-Z0-9.]+)?$")

    # =========================================================================
    # Issue #3 & PR #4: Multi-GPU Tests (100% extracted from main.qml)
    # =========================================================================

    def test_multi_gpu_command_scoping_and_pmon_syntax(self):
        """
        Verify Issue #3 / PR #4 fix by calling main.qml's actual buildProcessCmd():
        On multi-GPU systems (e.g. 2x RTX 5060 Ti at 0000:04:00.0 and 0000:2b:00.0):
        1. In buildProcessCmd, the -i flag MUST come after 'pmon -c 1'
           (since 'nvidia-smi -i <addr> pmon' fails with 'Option pmon is not recognized')
        2. Telemetry and standard nvidia-smi queries must be scoped to that card
        3. Two instances for different cards produce completely isolated commands
        """
        is_valid_fn = extract_js_function(self.main_qml_text, "isValidPciAddress")
        normalize_fn = extract_js_function(self.main_qml_text, "normalizePciAddress")
        build_proc_cmd_fn = extract_js_function(self.main_qml_text, "buildProcessCmd")

        js_harness = f"""
        const root = {{}};
        {is_valid_fn}
        {normalize_fn}
        {build_proc_cmd_fn}
        root.isValidPciAddress = isValidPciAddress;
        root.normalizePciAddress = normalizePciAddress;
        root.buildProcessCmd = buildProcessCmd;

        const cmd0 = buildProcessCmd("/usr/bin/nvidia-smi", "0000:04:00.0");
        const cmd1 = buildProcessCmd("/usr/bin/nvidia-smi", "0000:2B:00.0"); // uppercase hex input

        console.log(JSON.stringify({{ cmd0, cmd1 }}));
        """
        res = self.run_node_json(js_harness)
        cmd0 = res["cmd0"]
        cmd1 = res["cmd1"]

        # Card 0 verification
        self.assertIn("/usr/bin/nvidia-smi pmon -c 1 -i 0000:04:00.0;", cmd0)
        self.assertNotIn("-i 0000:04:00.0 pmon", cmd0)
        self.assertIn("/usr/bin/nvidia-smi -i 0000:04:00.0;", cmd0)
        self.assertIn("/usr/bin/nvidia-smi -i 0000:04:00.0 --query-gpu=", cmd0)

        # Card 1 verification (ensuring hex lowercase normalization: 2B -> 2b)
        self.assertIn("/usr/bin/nvidia-smi pmon -c 1 -i 0000:2b:00.0;", cmd1)
        self.assertNotIn("-i 0000:2b:00.0 pmon", cmd1)
        self.assertIn("/usr/bin/nvidia-smi -i 0000:2b:00.0;", cmd1)
        self.assertIn("/usr/bin/nvidia-smi -i 0000:2b:00.0 --query-gpu=", cmd1)

        # Complete isolation check
        self.assertNotEqual(cmd0, cmd1)
        self.assertNotIn("04:00.0", cmd1)
        self.assertNotIn("2b:00.0", cmd0)

    def test_multi_gpu_device_minor_fuser_resolution(self):
        """
        Verify multi-GPU device minor resolution (commit 6276e67) by calling
        main.qml's actual buildFuserCmd() and executing its shell pipeline against
        mocked /proc/driver/nvidia/gpus and /dev/nvidia* nodes.
        """
        is_valid_fn = extract_js_function(self.main_qml_text, "isValidPciAddress")
        normalize_fn = extract_js_function(self.main_qml_text, "normalizePciAddress")
        build_fuser_cmd_fn = extract_js_function(self.main_qml_text, "buildFuserCmd")

        cmds = self.run_node_json(
            f"""
            const root = {{}};
            {is_valid_fn}
            {normalize_fn}
            {build_fuser_cmd_fn}
            root.isValidPciAddress = isValidPciAddress;
            root.normalizePciAddress = normalizePciAddress;
            root.buildFuserCmd = buildFuserCmd;
            console.log(JSON.stringify({{
                gpu0: buildFuserCmd("0000:04:00.0"),
                gpu1: buildFuserCmd("0000:2B:00.0"),
                missing: buildFuserCmd("0000:99:00.0")
            }}));
            """
        )

        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            gpu0_info = tmp / "proc" / "driver" / "nvidia" / "gpus" / "0000:04:00.0"
            gpu1_info = tmp / "proc" / "driver" / "nvidia" / "gpus" / "0000:2b:00.0"
            dev_dir = tmp / "dev"
            gpu0_info.mkdir(parents=True)
            gpu1_info.mkdir(parents=True)
            dev_dir.mkdir(parents=True)

            (gpu0_info / "information").write_text("Model: RTX 5060 Ti\nDevice Minor: 0\n", encoding="utf-8")
            (gpu1_info / "information").write_text("Model: RTX 5060 Ti\nDevice Minor: 1\n", encoding="utf-8")
            (dev_dir / "nvidia0").write_text("", encoding="utf-8")
            (dev_dir / "nvidia1").write_text("", encoding="utf-8")

            def run_fuser_cmd(raw_cmd: str) -> str:
                # Redirect paths to mocked root and replace 'fuser' with 'echo' to inspect resolved args
                sandboxed = (
                    raw_cmd.replace("/proc/driver/nvidia/gpus", f"{tmp}/proc/driver/nvidia/gpus")
                    .replace("/dev/nvidia", f"{tmp}/dev/nvidia")
                    .replace("fuser ", "echo ")
                )
                res = subprocess.run(["sh", "-c", sandboxed], capture_output=True, text=True, check=True)
                return res.stdout.strip()

            out0 = run_fuser_cmd(cmds["gpu0"])
            out1 = run_fuser_cmd(cmds["gpu1"])
            out_missing = run_fuser_cmd(cmds["missing"])

            self.assertTrue(out0.startswith(f"{tmp}/dev/nvidia0 "))
            self.assertTrue(out1.startswith(f"{tmp}/dev/nvidia1 "))
            # When PCI address has no proc entry, falls back to /dev/nvidia0
            self.assertTrue(out_missing.startswith(f"{tmp}/dev/nvidia0 "))

    def test_multi_gpu_config_detection_and_selection(self):
        """
        Verify that in multi-GPU systems, the config dropdown parses all GPUs,
        preserves explicit selection of secondary GPUs, and auto-selects GPU 0
        if the configured address is missing or set to an invalid default.
        """
        normalize_fn = extract_js_function(self.config_qml_text, "normalizePciAddress")
        parse_gpus_fn = extract_js_function(self.config_qml_text, "parseDetectedGpus")
        resolve_gpu_fn = extract_js_function(self.config_qml_text, "resolveSelectedGpu")

        lspci_multi = (
            "0000:04:00.0 VGA compatible controller [0300]: NVIDIA Corporation [GeForce RTX 5060 Ti] (rev a1)\n"
            "0000:2b:00.0 VGA compatible controller [0300]: NVIDIA Corporation [GeForce RTX 5060 Ti] (rev a1)"
        )

        js_harness = f"""
        const page = {{}};
        {normalize_fn}
        {parse_gpus_fn}
        {resolve_gpu_fn}
        page.normalizePciAddress = normalizePciAddress;
        page.parseDetectedGpus = parseDetectedGpus;
        page.resolveSelectedGpu = resolveSelectedGpu;

        const gpus = parseDetectedGpus({json.dumps(lspci_multi)});
        const selectSecondExplicit = resolveSelectedGpu(gpus, "0000:2B:00.0");
        const selectDefaultMissing = resolveSelectedGpu(gpus, "0000:01:00.0");

        console.log(JSON.stringify({{ gpus, selectSecondExplicit, selectDefaultMissing }}));
        """
        res = self.run_node_json(js_harness)
        self.assertEqual(len(res["gpus"]), 2)
        self.assertEqual(res["gpus"][0]["address"], "0000:04:00.0")
        self.assertEqual(res["gpus"][1]["address"], "0000:2b:00.0")

        # Explicit selection of GPU 1 preserved
        self.assertEqual(res["selectSecondExplicit"], {"index": 1, "address": "0000:2b:00.0"})

        # Stale default 01:00.0 auto-selects GPU 0
        self.assertEqual(res["selectDefaultMissing"], {"index": 0, "address": "0000:04:00.0"})

    # =========================================================================
    # Issue #1: Process Sorting & VRAM Parsing Tests
    # =========================================================================

    def test_process_sorting_sm_mem_name(self):
        """
        Verify Issue #1:
        Ensure sortProcesses correctly handles:
        - sm (GPU %) descending and ascending
        - mem (VRAM) descending and ascending (with parseVramInMb)
        - name descending and ascending (case-insensitive)
        - secondary tie-breaker by process name
        """
        parse_vram_fn = extract_js_function(self.main_qml_text, "parseVramInMb")
        sort_procs_fn = extract_js_function(self.main_qml_text, "sortProcesses")

        js_harness = f"""
        {parse_vram_fn}
        {sort_procs_fn}

        const sample = [
            {{ pid: "101", name: "blender", sm: "45", mem: "4.5 GB" }},
            {{ pid: "102", name: "AlphaGame", sm: "90", mem: "8192 MiB" }},
            {{ pid: "103", name: "zeta-stream", sm: "10", mem: "512 MB" }},
            {{ pid: "104", name: "betabot", sm: "45", mem: "2.0 GB" }}
        ];

        const sortBySmDesc = sortProcesses(sample, "sm", true);
        const sortBySmAsc = sortProcesses(sample, "sm", false);
        const sortByMemDesc = sortProcesses(sample, "mem", true);
        const sortByNameAsc = sortProcesses(sample, "name", false);
        const sortByNameDesc = sortProcesses(sample, "name", true);

        console.log(JSON.stringify({{
            sortBySmDesc: sortBySmDesc.map(p => p.name),
            sortBySmAsc: sortBySmAsc.map(p => p.name),
            sortByMemDesc: sortByMemDesc.map(p => p.name),
            sortByNameAsc: sortByNameAsc.map(p => p.name),
            sortByNameDesc: sortByNameDesc.map(p => p.name),
        }}));
        """
        res = self.run_node_json(js_harness)

        self.assertEqual(res["sortBySmDesc"], ["AlphaGame", "betabot", "blender", "zeta-stream"])
        self.assertEqual(res["sortBySmAsc"], ["zeta-stream", "betabot", "blender", "AlphaGame"])
        self.assertEqual(res["sortByMemDesc"], ["AlphaGame", "blender", "betabot", "zeta-stream"])
        self.assertEqual(res["sortByNameAsc"], ["AlphaGame", "betabot", "blender", "zeta-stream"])
        self.assertEqual(res["sortByNameDesc"], ["zeta-stream", "blender", "betabot", "AlphaGame"])

    def test_vram_parsing_units(self):
        """Verify parseVramInMb converts various VRAM units (GiB, GB, MiB, MB, %) correctly."""
        parse_vram_fn = extract_js_function(self.main_qml_text, "parseVramInMb")

        js_harness = f"""
        {parse_vram_fn}

        const out = {{
            valGib: parseVramInMb("1.5 GiB"),
            valGb: parseVramInMb("2 GB"),
            valMib: parseVramInMb("20388MiB"),
            valMb: parseVramInMb("512 MB"),
            valPercent: parseVramInMb("25%"),
            valZero: parseVramInMb("0 MB"),
            valEmpty: parseVramInMb(""),
            valNull: parseVramInMb(null),
        }};
        console.log(JSON.stringify(out));
        """
        res = self.run_node_json(js_harness)
        self.assertEqual(res["valGib"], 1536)
        self.assertEqual(res["valGb"], 2048)
        self.assertEqual(res["valMib"], 20388)
        self.assertEqual(res["valMb"], 512)
        self.assertEqual(res["valPercent"], 25)
        self.assertEqual(res["valZero"], 0)
        self.assertEqual(res["valEmpty"], 0)
        self.assertEqual(res["valNull"], 0)

    # =========================================================================
    # Issue #2: Process Filtering & Telemetry Parsing Tests (100% from main.qml)
    # =========================================================================

    def test_user_process_filtering(self):
        """
        Verify Issue #2:
        Ensure system/compositor processes (kwin_wayland, xwayland, plasmashell, systemd, xorg)
        are excluded so the GPU can safely enter autosuspend (D3cold), while user applications
        are recognized as active user processes.
        """
        is_user_proc_fn = extract_js_function(self.main_qml_text, "isUserProcess")

        js_harness = f"""
        {is_user_proc_fn}

        const systemProcs = [
            {{ name: "/usr/bin/kwin_wayland" }},
            {{ name: "kwin_wayland" }},
            {{ name: "xwayland" }},
            {{ name: "/usr/bin/plasmashell" }},
            {{ name: "/usr/libexec/Xorg" }},
            {{ name: "systemd" }}
        ];

        const userProcs = [
            {{ name: "llama-server" }},
            {{ name: "/usr/bin/blender" }},
            {{ name: "steam" }},
            {{ name: "firefox" }},
            {{ name: "game.exe" }},
            {{ name: "C:\\\\Program Files\\\\Game\\\\CyberGame.exe" }}
        ];

        const systemResults = systemProcs.map(isUserProcess);
        const userResults = userProcs.map(isUserProcess);

        console.log(JSON.stringify({{ systemResults, userResults }}));
        """
        res = self.run_node_json(js_harness)
        self.assertTrue(all(r is False for r in res["systemResults"]))
        self.assertTrue(all(r is True for r in res["userResults"]))

    def test_telemetry_csv_parsing(self):
        """
        Verify main.qml's actual parseTelemetryCsv() function:
        - Memory used and total
        - GPU temperature
        - Power draw floating-point values & [N/A]
        - GPU utilization (%) and P-state (e.g. P0, P8)
        - Backward compatibility with 4-column CSV
        """
        parse_telemetry_fn = extract_js_function(self.main_qml_text, "parseTelemetryCsv")

        js_harness = f"""
        {parse_telemetry_fn}

        const standard = parseTelemetryCsv("1400.00, 16384.00, 46, 28.64, 42, P0");
        const full9Col = parseTelemetryCsv("1400.00, 16384.00, 46, 28.64, 42, P0, 115.00, 45, 1850");
        const withNA = parseTelemetryCsv("0.00, 8192.00, 40, [N/A], [N/A], [N/A], [N/A], [N/A], [N/A]");
        const lowPower4Col = parseTelemetryCsv("2.00, 16384.00, 34, 9.71");
        const empty = parseTelemetryCsv("");

        console.log(JSON.stringify({{ standard, full9Col, withNA, lowPower4Col, empty }}));
        """
        res = self.run_node_json(js_harness)
        self.assertEqual(
            res["standard"],
            {"usedMb": 1400, "totalMb": 16384, "tempC": 46, "powerW": 28.6, "utilPct": 42, "pstate": "P0", "powerLimitW": None, "fanSpeedPct": None, "gpuClockMhz": None},
        )
        self.assertEqual(
            res["full9Col"],
            {"usedMb": 1400, "totalMb": 16384, "tempC": 46, "powerW": 28.6, "utilPct": 42, "pstate": "P0", "powerLimitW": 115.0, "fanSpeedPct": 45, "gpuClockMhz": 1850},
        )
        self.assertEqual(
            res["withNA"],
            {"usedMb": 0, "totalMb": 8192, "tempC": 40, "powerW": None, "utilPct": None, "pstate": "", "powerLimitW": None, "fanSpeedPct": None, "gpuClockMhz": None},
        )
        self.assertEqual(
            res["lowPower4Col"],
            {"usedMb": 2, "totalMb": 16384, "tempC": 34, "powerW": 9.7, "utilPct": None, "pstate": "", "powerLimitW": None, "fanSpeedPct": None, "gpuClockMhz": None},
        )
        self.assertIsNone(res["empty"])

    # =========================================================================
    # Recent Store Issue: RTX 5090 & Topology Auto-Detection Tests
    # =========================================================================

    def test_main_qml_functions_and_5090_detection(self):
        """Verify normalization, clean model name, and auto-detect shell command generation."""
        is_valid_fn = extract_js_function(self.main_qml_text, "isValidPciAddress")
        normalize_fn = extract_js_function(self.main_qml_text, "normalizePciAddress")
        clean_model_fn = extract_js_function(self.main_qml_text, "cleanGpuModelName")
        build_cmd_fn = extract_js_function(self.main_qml_text, "buildGpuDetectCmd")
        parse_detect_fn = extract_js_function(self.main_qml_text, "parseGpuDetectOutput")

        js_harness = f"""
        const root = {{}};
        {is_valid_fn}
        {normalize_fn}
        {clean_model_fn}
        {build_cmd_fn}
        {parse_detect_fn}
        root.isValidPciAddress = isValidPciAddress;
        root.normalizePciAddress = normalizePciAddress;
        root.cleanGpuModelName = cleanGpuModelName;
        root.buildGpuDetectCmd = buildGpuDetectCmd;
        root.parseGpuDetectOutput = parseGpuDetectOutput;

        const out = {{
            normStandard: normalizePciAddress("0000:02:00.0"),
            normUpper: normalizePciAddress("0000:0A:00.0"),
            normSmi8Digit: normalizePciAddress("00000000:02:00.0"),
            normShort: normalizePciAddress("02:00.0"),
            normDotTypo1: normalizePciAddress("0000:02.00.0"),
            normDotTypo2: normalizePciAddress("02.00.0"),
            normDisplayLabel: normalizePciAddress("0000:02:00.0: GeForce RTX 5090 Max-Q/Mobile"),
            model5090Proc: cleanGpuModelName("NVIDIA GeForce RTX 5090 Laptop GPU"),
            model5090Lspci: cleanGpuModelName("GeForce RTX 5090 Max-Q/Mobile"),
            model3070MaxQ: cleanGpuModelName("NVIDIA GeForce RTX 3070 with Max-Q Design"),
            parsedDetect: parseGpuDetectOutput("ADDR=0000:02:00.0\\nMODEL=NVIDIA GeForce RTX 5090 Laptop GPU\\n"),
            cmdDefault: buildGpuDetectCmd("0000:01:00.0")
        }};
        console.log(JSON.stringify(out));
        """
        res = self.run_node_json(js_harness)

        self.assertEqual(res["normStandard"], "0000:02:00.0")
        self.assertEqual(res["normUpper"], "0000:0a:00.0")
        self.assertEqual(res["normSmi8Digit"], "0000:02:00.0")
        self.assertEqual(res["normShort"], "0000:02:00.0")
        self.assertEqual(res["normDotTypo1"], "0000:02:00.0")
        self.assertEqual(res["normDotTypo2"], "0000:02:00.0")
        self.assertEqual(res["normDisplayLabel"], "0000:02:00.0")

        self.assertEqual(res["model5090Proc"], "RTX 5090")
        self.assertEqual(res["model5090Lspci"], "RTX 5090")
        self.assertEqual(res["model3070MaxQ"], "RTX 3070 Max-Q")

        self.assertEqual(
            res["parsedDetect"],
            {"address": "0000:02:00.0", "model": "RTX 5090"},
        )

        # Test the shell command generated by buildGpuDetectCmd against a mocked
        # sysfs/proc tree where 0000:01:00.0 does NOT exist and the 5090 is at 0000:02:00.0
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            gpu_dir = tmp / "proc" / "driver" / "nvidia" / "gpus" / "0000:02:00.0"
            gpu_dir.mkdir(parents=True)
            (gpu_dir / "information").write_text(
                "Model:\t\t NVIDIA GeForce RTX 5090 Laptop GPU\n"
                "Bus Location:\t 0000:02:00.0\n"
                "Device Minor:\t 0\n",
                encoding="utf-8",
            )
            (tmp / "sys" / "bus" / "pci" / "drivers" / "nvidia").mkdir(parents=True)

            sandboxed_cmd = (
                res["cmdDefault"]
                .replace("/proc/driver/nvidia/gpus", f"{tmp}/proc/driver/nvidia/gpus")
                .replace("/sys/bus/pci/drivers/nvidia", f"{tmp}/sys/bus/pci/drivers/nvidia")
            )
            proc = subprocess.run(
                ["sh", "-c", sandboxed_cmd],
                capture_output=True,
                text=True,
                check=True,
            )
            parsed = self.run_node_json(
                f"""
                const root = {{}};
                {normalize_fn}
                {clean_model_fn}
                {parse_detect_fn}
                root.normalizePciAddress = normalizePciAddress;
                root.cleanGpuModelName = cleanGpuModelName;
                console.log(JSON.stringify(parseGpuDetectOutput({json.dumps(proc.stdout)})));
                """
            )
            self.assertEqual(parsed["address"], "0000:02:00.0")
            self.assertEqual(parsed["model"], "RTX 5090")

    def test_rtx_5090_nvidia_smi_process_table_parsing(self):
        """
        Verify main.qml's actual parseProcessData() function end-to-end with
        nvidia-smi 595+ driver output, pmon merging, path stripping, and utilization fallback.
        """
        is_user_proc_fn = extract_js_function(self.main_qml_text, "isUserProcess")
        parse_proc_data_fn = extract_js_function(self.main_qml_text, "parseProcessData")

        pmon_output = """# gpu         pid   type     sm    mem    enc    dec    jpg    ofa    command
# Idx           #    C/G      %      %      %      %      %      %    name
    0        6762      C     35     83      -      -      -      -    llama-server
"""
        smi_output = """
Thu Nov 5 10:29:53 2026
+-----------------------------------------------------------------------------------------+
| NVIDIA-SMI 595.99.02 Driver Version: 595.99.02 CUDA Version: 13.2 |
+-----------------------------------------+------------------------+----------------------+
| GPU Name Persistence-M | Bus-Id Disp.A | Volatile Uncorr. ECC |
| Fan Temp Perf Pwr:Usage/Cap | Memory-Usage | GPU-Util Compute M. |
| | | MIG M. |
|=========================================+========================+======================|
| 0 NVIDIA GeForce RTX 5090 ... Off | 00000000:02:00.0 Off | N/A |
| N/A 49C P8 5W / 100W | 20398MiB / 24463MiB | 0% Default |
| | | N/A |
+-----------------------------------------+------------------------+----------------------+

+-----------------------------------------------------------------------------------------+
| Processes: |
| GPU GI CI PID Type Process name GPU Memory |
| ID ID Usage |
|=========================================================================================|
| 0 N/A N/A 6762 C ...local/lib/ollama/llama-server 20388MiB |
+-----------------------------------------------------------------------------------------+
"""
        js_harness = f"""
        const root = {{}};
        {is_user_proc_fn}
        {parse_proc_data_fn}
        root.isUserProcess = isUserProcess;
        root.parseProcessData = parseProcessData;

        const resultWithPmon = parseProcessData({json.dumps(pmon_output)}, {json.dumps(smi_output)}, {{}});
        const resultNoPmon = parseProcessData("", {json.dumps(smi_output)}, {{}});

        console.log(JSON.stringify({{ resultWithPmon, resultNoPmon }}));
        """
        res = self.run_node_json(js_harness)

        self.assertEqual(
            res["resultWithPmon"]["processes"],
            [
                {
                    "pid": "6762",
                    "type": "C",
                    "sm": "35",
                    "mem": "20388MiB",
                    "name": "llama-server",
                    "fullName": "...local/lib/ollama/llama-server",
                }
            ],
        )
        self.assertEqual(
            res["resultNoPmon"]["processes"],
            [
                {
                    "pid": "6762",
                    "type": "C",
                    "sm": "0",
                    "mem": "20388MiB",
                    "name": "llama-server",
                    "fullName": "...local/lib/ollama/llama-server",
                }
            ],
        )

    def test_shell_input_validation_and_safe_exe_icon_cmd(self):
        """
        Verify security & safety fixes:
        1. Invalid PCI addresses are rejected from shell commands (no injection)
        2. Non-numeric PIDs are rejected by buildKillCmd()
        3. buildExeIconExtractCmd() uses mktemp -d and never touches /tmp/*_*.png
        4. buildGpuDetectCmd() detects GPUs on non-0000 PCI domains (e.g. 0001:02:00.0)
        """
        is_valid_fn = extract_js_function(self.main_qml_text, "isValidPciAddress")
        normalize_fn = extract_js_function(self.main_qml_text, "normalizePciAddress")
        build_proc_fn = extract_js_function(self.main_qml_text, "buildProcessCmd")
        build_fuser_fn = extract_js_function(self.main_qml_text, "buildFuserCmd")
        build_detect_fn = extract_js_function(self.main_qml_text, "buildGpuDetectCmd")
        build_kill_fn = extract_js_function(self.main_qml_text, "buildKillCmd")
        build_icon_fn = extract_js_function(self.main_qml_text, "buildExeIconExtractCmd")

        js_harness = f"""
        const root = {{}};
        {is_valid_fn}
        {normalize_fn}
        {build_proc_fn}
        {build_fuser_fn}
        {build_detect_fn}
        {build_kill_fn}
        {build_icon_fn}
        root.isValidPciAddress = isValidPciAddress;
        root.normalizePciAddress = normalizePciAddress;

        const out = {{
            validPci: isValidPciAddress("0001:02:00.0"),
            badPci: isValidPciAddress("0000:01:00.0; rm -rf /"),
            procBadPci: buildProcessCmd("/usr/bin/nvidia-smi", "0000:01:00.0;id"),
            fuserBadPci: buildFuserCmd("0000:01:00.0;id"),
            detectBadPci: buildGpuDetectCmd("0000:01:00.0;id"),
            killValid: buildKillCmd("1234", false),
            killForce: buildKillCmd("1234", true),
            killBad: buildKillCmd("1234;id", false),
            iconCmd: buildExeIconExtractCmd("C:\\\\Games\\\\MyGame.exe", "/home/testuser"),
        }};
        console.log(JSON.stringify(out));
        """
        res = self.run_node_json(js_harness)

        self.assertTrue(res["validPci"])
        self.assertFalse(res["badPci"])
        self.assertNotIn(";id", res["procBadPci"])
        self.assertNotIn(";id", res["fuserBadPci"])
        self.assertNotIn(";id", res["detectBadPci"])
        self.assertEqual(res["killValid"], "kill 1234")
        self.assertEqual(res["killForce"], "kill -9 1234")
        self.assertEqual(res["killBad"], "")
        self.assertIn("mktemp -d", res["iconCmd"])
        self.assertNotIn("/tmp/*_*.png", res["iconCmd"])

        # Verify non-0000 PCI domain detection in mocked sysfs/proc
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            gpu_dir = tmp / "proc" / "driver" / "nvidia" / "gpus" / "0001:02:00.0"
            gpu_dir.mkdir(parents=True)
            (gpu_dir / "information").write_text("Model: NVIDIA RTX A5000\n", encoding="utf-8")
            (tmp / "sys" / "bus" / "pci" / "drivers" / "nvidia").mkdir(parents=True)

            sandboxed = (
                res["detectBadPci"]
                .replace("/proc/driver/nvidia/gpus", f"{tmp}/proc/driver/nvidia/gpus")
                .replace("/sys/bus/pci/drivers/nvidia", f"{tmp}/sys/bus/pci/drivers/nvidia")
            )
            proc = subprocess.run(["sh", "-c", sandboxed], capture_output=True, text=True, check=True)
            self.assertIn("ADDR=0001:02:00.0", proc.stdout)
            self.assertIn("MODEL=NVIDIA RTX A5000", proc.stdout)

    # =========================================================================
    # Icon Resolution Tests (Native, Flatpak, Steam, KDE TasksModel, Bottles/Wine)
    # =========================================================================

    def test_icon_resolution_across_app_types(self):
        """
        Verify resolveProcessIcon, resolveProcessFallbackIcon, and matchTaskIconFromList
        across native apps, Flatpaks, Steam games, KDE TasksModel windows (including
        Flatpak/Bottles PID mismatches), and generic icon filtering.
        """
        is_generic_fn = extract_js_function(self.main_qml_text, "isGenericTaskIcon")
        match_task_fn = extract_js_function(self.main_qml_text, "matchTaskIconFromList")
        resolve_icon_fn = extract_js_function(self.main_qml_text, "resolveProcessIcon")
        fallback_icon_fn = extract_js_function(self.main_qml_text, "resolveProcessFallbackIcon")

        js_harness = f"""
        const mockTasks = [
            {{ pid: 4001, appId: "org.godotengine.Godot", appName: "Godot", display: "Godot Engine", icon: "godot" }},
            {{ pid: 9999, appId: "wine", appName: "Azeroth Survivors", display: "Azeroth Survivors", icon: {{ __qicon: "azeroth_wm_icon" }} }},
            {{ pid: 5005, appId: "xwayland", appName: "MyGame", display: "MyGame", icon: "xorg" }},
        ];
        const root = {{
            userHome: "/home/tester",
            steamAppMap: {{ "cybergame": "1091500" }},
            findTaskIcon: (pid, name) => matchTaskIconFromList(mockTasks, pid, name),
        }};
        {is_generic_fn}
        {match_task_fn}
        {resolve_icon_fn}
        {fallback_icon_fn}
        root.isGenericTaskIcon = isGenericTaskIcon;
        root.matchTaskIconFromList = matchTaskIconFromList;

        const out = {{
            nativeFirefox: resolveProcessIcon("/usr/lib/firefox/firefox", "1001", 0),
            nativeKwin: resolveProcessIcon("kwin_wayland", "1002", 0),
            taskExactPid: resolveProcessIcon("/usr/bin/godot4", "4001", 0),
            bottlesTitleMatch: resolveProcessIcon("C:\\\\Games\\\\AzerothSurvivors.exe", "7777", 0),
            genericTaskSkipped: resolveProcessIcon("MyGame.exe", "5005", 0),
            steamNative: resolveProcessIcon("cybergame.bin", "6001", 0),
            steamFallback: resolveProcessFallbackIcon("cybergame.exe"),
            wineFallback: resolveProcessFallbackIcon("wine64-preloader"),
            exeFallback: resolveProcessFallbackIcon("AzerothSurvivors.exe"),
        }};
        console.log(JSON.stringify(out));
        """
        res = self.run_node_json(js_harness)

        self.assertEqual(res["nativeFirefox"], "org.mozilla.firefox")
        self.assertEqual(res["nativeKwin"], "kwin")
        self.assertEqual(res["taskExactPid"], "godot")
        # Bottles/Flatpak PID differs (7777 vs 9999), matched by window title -> live QIcon
        self.assertEqual(res["bottlesTitleMatch"], {"__qicon": "azeroth_wm_icon"})
        # Generic "xorg" task icon is ignored so it falls through to cached .exe icon
        self.assertEqual(
            res["genericTaskSkipped"],
            "file:///home/tester/.cache/nvidia_status_applet_icons/mygame.png",
        )
        self.assertEqual(
            res["steamNative"],
            "file:///home/tester/.local/share/Steam/appcache/librarycache/1091500/logo.png",
        )
        self.assertEqual(res["steamFallback"], "steam_icon_1091500")
        self.assertEqual(res["wineFallback"], "wine")
        self.assertEqual(res["exeFallback"], "steam")

    def test_exe_icon_extractor_proc_maps_cwd_and_wine_z_drive(self):
        """
        Verify buildExeIconExtractCmd resolves .exe paths for Wine/Bottles/Proton via:
        1. /proc/<pid>/maps (including paths with spaces)
        2. /proc/<pid>/cwd + basename
        3. /proc/<pid>/cmdline with Wine Z:\\... path
        and extracts the largest PNG into ~/.cache/nvidia_status_applet_icons/.
        """
        build_icon_fn = extract_js_function(self.main_qml_text, "buildExeIconExtractCmd")

        def run_extraction_scenario(mode: str):
            with tempfile.TemporaryDirectory() as tmpdir:
                tmp = Path(tmpdir)
                home = tmp / "home"
                fake_bin = tmp / "bin"
                proc_pid = tmp / "proc" / "4242"
                game_dir = home / "Games" / "Azeroth Survivors"
                home.mkdir(parents=True)
                fake_bin.mkdir(parents=True)
                proc_pid.mkdir(parents=True)
                game_dir.mkdir(parents=True)

                exe_file = game_dir / "AzerothSurvivors.exe"
                exe_file.write_text("MZ_FAKE_PE", encoding="utf-8")

                # Stub wrestool & icotool to verify the full pipeline end-to-end
                wrestool = fake_bin / "wrestool"
                wrestool.write_text("#!/bin/sh\necho FAKE_ICO\n", encoding="utf-8")
                wrestool.chmod(0o755)
                icotool = fake_bin / "icotool"
                icotool.write_text(
                    "#!/bin/sh\n"
                    "out=\"$3\"\n"
                    "printf 'small' > \"$out/icon_16x16.png\"\n"
                    "printf 'much_larger_png_payload' > \"$out/icon_256x256.png\"\n",
                    encoding="utf-8",
                )
                icotool.chmod(0o755)

                if mode == "maps":
                    (proc_pid / "maps").write_text(
                        f"00400000-00401000 r-xp 00000000 00:25 12345 {exe_file}\n",
                        encoding="utf-8",
                    )
                elif mode == "cwd":
                    (proc_pid / "cwd").symlink_to(game_dir)
                elif mode == "cmdline_z":
                    win_z = "Z:" + str(exe_file).replace("/", "\\")
                    (proc_pid / "cmdline").write_bytes(
                        b"wine64\x00" + win_z.encode("utf-8") + b"\x00--fullscreen\x00"
                    )

                cmd = self.run_node_json(
                    f"""
                    {build_icon_fn}
                    console.log(JSON.stringify(buildExeIconExtractCmd("AzerothSurvivors.exe", {json.dumps(str(home))}, "4242")));
                    """
                )
                sandboxed = cmd.replace("/proc/4242", str(proc_pid))
                env = os.environ.copy()
                env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"
                subprocess.run(["sh", "-c", sandboxed], env=env, capture_output=True, text=True, check=True)

                cached = home / ".cache" / "nvidia_status_applet_icons" / "azerothsurvivors.png"
                self.assertTrue(cached.exists(), f"Expected cached icon for mode={mode}")
                self.assertEqual(cached.read_text(encoding="utf-8"), "much_larger_png_payload")

        for scenario in ("maps", "cwd", "cmdline_z"):
            run_extraction_scenario(scenario)

    def test_settings_proc_nvidia_fallback_without_lspci(self):
        """
        Verify configGeneral.qml's buildDetectGpusCmd() falls back to
        /proc/driver/nvidia/gpus/*/information when lspci produces no output.
        """
        normalize_fn = extract_js_function(self.config_qml_text, "normalizePciAddress")
        build_detect_fn = extract_js_function(self.config_qml_text, "buildDetectGpusCmd")
        parse_gpus_fn = extract_js_function(self.config_qml_text, "parseDetectedGpus")

        cmd = self.run_node_json(
            f"""
            {build_detect_fn}
            console.log(JSON.stringify(buildDetectGpusCmd()));
            """
        )

        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            gpu_dir = tmp / "proc" / "driver" / "nvidia" / "gpus" / "0000:02:00.0"
            gpu_dir.mkdir(parents=True)
            (gpu_dir / "information").write_text(
                "Model:\t\t NVIDIA GeForce RTX 5090 Laptop GPU\n",
                encoding="utf-8",
            )
            fake_bin = tmp / "bin"
            fake_bin.mkdir()
            fake_lspci = fake_bin / "lspci"
            fake_lspci.write_text("#!/bin/sh\nexit 127\n", encoding="utf-8")
            fake_lspci.chmod(0o755)

            sandboxed = cmd.replace("/proc/driver/nvidia/gpus", f"{tmp}/proc/driver/nvidia/gpus")
            env = os.environ.copy()
            env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"
            proc = subprocess.run(["sh", "-c", sandboxed], env=env, capture_output=True, text=True, check=True)

            parsed = self.run_node_json(
                f"""
                const page = {{}};
                {normalize_fn}
                {parse_gpus_fn}
                page.normalizePciAddress = normalizePciAddress;
                console.log(JSON.stringify(parseDetectedGpus({json.dumps(proc.stdout)})));
                """
            )
            self.assertEqual(
                parsed,
                [{"address": "0000:02:00.0", "display": "0000:02:00.0: NVIDIA GeForce RTX 5090 Laptop GPU"}],
            )

    def test_background_cmd_diagnostics_and_process_types(self):
        """
        Verify new features:
        1. buildProcessCmd(..., false) skips pmon for lightweight background polling
        2. buildFuserCmd includes /dev/nvidia-uvm
        3. parseDiagnosticsOutput parses display, blocker, HDMI audio, PM control, and DPM
        4. formatProcessType maps G / C / C+G to readable labels
        """
        is_valid_fn = extract_js_function(self.main_qml_text, "isValidPciAddress")
        normalize_fn = extract_js_function(self.main_qml_text, "normalizePciAddress")
        build_proc_fn = extract_js_function(self.main_qml_text, "buildProcessCmd")
        build_fuser_fn = extract_js_function(self.main_qml_text, "buildFuserCmd")
        build_diag_fn = extract_js_function(self.main_qml_text, "buildDiagnosticsCmd")
        parse_diag_fn = extract_js_function(self.main_qml_text, "parseDiagnosticsOutput")
        fmt_type_fn = extract_js_function(self.main_qml_text, "formatProcessType")

        diag_sample = "\n".join([
            "PM_CONTROL=on",
            "DPM=0",
            "DISPLAY=card1-HDMI-A-1",
            "BLOCKER=1234:ffmpeg",
            "AUDIO_ACTIVE=0000:01:00.1",
        ])

        js_harness = f"""
        const root = {{}};
        const i18n = (s, a) => a !== undefined ? s.replace("%1", a) : s;
        {is_valid_fn}
        {normalize_fn}
        {build_proc_fn}
        {build_fuser_fn}
        {build_diag_fn}
        {parse_diag_fn}
        {fmt_type_fn}
        root.isValidPciAddress = isValidPciAddress;
        root.normalizePciAddress = normalizePciAddress;

        const bgCmd = buildProcessCmd("/usr/bin/nvidia-smi", "0000:01:00.0", false);
        const fgCmd = buildProcessCmd("/usr/bin/nvidia-smi", "0000:01:00.0", true);
        const fuserCmd = buildFuserCmd("0000:01:00.0");
        const diagCmd = buildDiagnosticsCmd("0000:01:00.0");
        const diagParsed = parseDiagnosticsOutput({json.dumps(diag_sample)});
        const types = {{
            g: formatProcessType("G"),
            c: formatProcessType("C"),
            cg: formatProcessType("C+G"),
        }};
        console.log(JSON.stringify({{ bgCmd, fgCmd, fuserCmd, diagCmd, diagParsed, types }}));
        """
        res = self.run_node_json(js_harness)
        self.assertNotIn("pmon", res["bgCmd"])
        self.assertIn("---TELEMETRY---", res["bgCmd"])
        self.assertIn("pmon -c 1", res["fgCmd"])
        self.assertIn("/dev/nvidia-uvm", res["fuserCmd"])
        self.assertIn("0000:01:00.1", res["diagCmd"])
        self.assertEqual(len(res["diagParsed"]), 5)
        self.assertEqual(res["types"], {"g": "Graphics", "c": "Compute", "cg": "Graphics + Compute"})


if __name__ == "__main__":
    unittest.main(verbosity=2)
