#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Opens the locked exports that test/export_lock_test.dart wrote (STEADY_LOCK_SAMPLES) with
tools that aren't Steady's: qpdf for the PDF report, msoffcrypto-tool for the workbook. The ID
number must open each, a wrong one must not, and what comes out must be the whole file.

    python3 tool/check_locks.py /tmp/locks
"""
import io
import subprocess
import sys

import msoffcrypto

ID = "8001015009087"
WRONG = "8001015009088"


def main(d):
    bad = []

    def check(what, ok, detail=""):
        print(("ok    " if ok else "FAIL  ") + what + (f": {detail}" if detail and not ok else ""))
        if not ok:
            bad.append(what)

    pdf = f"{d}/report.pdf"
    r = subprocess.run(["qpdf", f"--password={ID}", "--check", pdf], capture_output=True, text=True)
    check("the PDF opens in qpdf with the ID number, and its structure checks out", r.returncode == 0, r.stdout + r.stderr)
    r = subprocess.run(["qpdf", "--show-encryption", f"--password={ID}", pdf], capture_output=True, text=True)
    check("the PDF is AES-256 (revision 6)", "R = 6" in r.stdout, r.stdout + r.stderr)
    r = subprocess.run(["qpdf", f"--password={WRONG}", "--check", pdf], capture_output=True, text=True)
    check("a wrong ID number doesn't open the PDF", r.returncode != 0 and "invalid password" in (r.stdout + r.stderr), r.stdout + r.stderr)
    r = subprocess.run(["qpdf", "--check", pdf], capture_output=True, text=True)
    check("no password doesn't open the PDF", r.returncode != 0, r.stdout + r.stderr)
    r = subprocess.run(["qpdf", f"--password={ID}", "--qdf", "--object-streams=disable", pdf, "-"], capture_output=True)
    check("opened, the PDF's text is all there (the title with the patient's name)", r.returncode == 0 and b"Megan" in r.stdout,
          r.stderr.decode(errors="replace"))

    locked = open(f"{d}/workbook.xlsx", "rb").read()
    plain = open(f"{d}/workbook-plain.xlsx", "rb").read()
    try:
        f = msoffcrypto.OfficeFile(io.BytesIO(locked))
        f.load_key(password=ID, verify_password=True)
        out = io.BytesIO()
        f.decrypt(out, verify_integrity=True)
        check("the workbook opens with the ID number, its integrity checked, the same workbook as before", out.getvalue() == plain)
    except Exception as e:  # noqa: BLE001
        check("the workbook opens with the ID number", False, repr(e))
    try:
        g = msoffcrypto.OfficeFile(io.BytesIO(locked))
        g.load_key(password=WRONG, verify_password=True)
        check("a wrong ID number doesn't open the workbook", False, "it was accepted")
    except Exception:  # noqa: BLE001
        check("a wrong ID number doesn't open the workbook", True)

    if bad:
        sys.exit(f"{len(bad)} failed")


if __name__ == "__main__":
    main(sys.argv[1])
