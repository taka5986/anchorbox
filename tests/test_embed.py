#!/usr/bin/env python3
"""Pull literal blocks out of a rendered Lima YAML and syntax-check them."""

import os
import subprocess
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def literal_blocks(text):
    lines = text.splitlines()
    blocks = []
    i = 0
    while i < len(lines):
        if lines[i].rstrip().endswith(": |"):
            i += 1
            buf = []
            indent = None
            while i < len(lines):
                line = lines[i]
                if line.strip() == "":
                    buf.append("")
                    i += 1
                    continue
                got = len(line) - len(line.lstrip(" "))
                if indent is None:
                    indent = got
                if got < indent:
                    break
                buf.append(line[indent:])
                i += 1
            blocks.append("\n".join(buf) + "\n")
            continue
        i += 1
    return blocks


class EmbedTest(unittest.TestCase):
    def test_rendered_blocks_parse(self):
        env = os.environ.copy()
        env["NO_COLOR"] = "1"
        base = tempfile.mkdtemp()
        env["HOME"] = os.path.join(base, "home")
        os.makedirs(env["HOME"])
        env["ANCHORBOX_CONFIG_DIR"] = os.path.join(base, "cfg")
        env["ANCHORBOX_STATE_DIR"] = os.path.join(base, "state")
        env["ANCHORBOX_DATA_DIR"] = os.path.join(base, "data")
        cli = os.path.join(ROOT, "bin", "anchorbox")
        subprocess.check_call([cli, "init", "dev"], env=env, stdout=subprocess.DEVNULL)
        yaml = subprocess.check_output([cli, "render", "dev", "--yaml"], env=env, text=True)
        self.assertNotIn("{{", yaml)
        blocks = literal_blocks(yaml)
        self.assertGreaterEqual(len(blocks), 8)
        saw_python = saw_shell = False
        for block in blocks:
            if block.startswith("#!/usr/bin/env python"):
                saw_python = True
                path = os.path.join(base, "forwarder.py")
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write(block)
                subprocess.check_call(["python3", "-m", "py_compile", path])
            elif block.startswith("#!"):
                saw_shell = True
                path = os.path.join(base, "script")
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write(block)
                shell = "bash" if "bash" in block.splitlines()[0] else "sh"
                subprocess.check_call([shell, "-n", path])
        self.assertTrue(saw_python)
        self.assertTrue(saw_shell)


if __name__ == "__main__":
    unittest.main()
