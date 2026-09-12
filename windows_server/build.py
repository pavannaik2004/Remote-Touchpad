# ─────────────────────────────────────────────────────────────────────────────
# build.py  –  Build script for RemoteTouchpad installer
# ─────────────────────────────────────────────────────────────────────────────
"""
Builds the Remote Touchpad Windows installer.

Usage (from windows_server/ directory):
    python build.py         # Full build (PyInstaller + NSIS)
    python build.py --exe   # Only PyInstaller (no installer)

Requirements:
    - PyInstaller 6.11.1+
    - NSIS (for installer) - download from https://nsis.sourceforge.io/
    - Visual C++ Build Tools (for some pyinstaller dependencies)

Output:
    - build/app/RemoteTouchpad.exe           → PyInstaller standalone executable
    - dist/RemoteTouchpadSetup.exe          → NSIS installer
"""

import os
import sys
import subprocess
import shutil
import argparse
from pathlib import Path

# The banners below use box-drawing characters, and a stock Windows console is
# cp1252 — printing them raises UnicodeEncodeError before any build work starts.
# Switch the streams to UTF-8, falling back to replacement characters on the
# consoles that still cannot render them.
for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass


def log(msg: str, color: str = "") -> None:
    """Print a colored log message."""
    colors = {
        "green": "\033[92m",
        "blue": "\033[94m",
        "yellow": "\033[93m",
        "red": "\033[91m",
        "reset": "\033[0m",
    }
    c = colors.get(color, "")
    r = colors["reset"]
    print(f"{c}{msg}{r}")


def run_command(cmd: list[str], description: str) -> bool:
    """Run a shell command and return success status."""
    log(f"\n{'='*70}", "blue")
    log(f"  {description}", "blue")
    log(f"{'='*70}", "blue")
    
    try:
        result = subprocess.run(cmd, check=False)
        if result.returncode != 0:
            log(f"✗ {description} failed (exit code: {result.returncode})", "red")
            return False
        log(f"✓ {description} completed", "green")
        return True
    except FileNotFoundError as e:
        log(f"✗ Command not found: {e}", "red")
        return False
    except Exception as e:
        log(f"✗ Error: {e}", "red")
        return False


def build_pyinstaller(spec_file: str) -> bool:
    """Build executable with PyInstaller."""
    cmd = [sys.executable, "-m", "PyInstaller", spec_file, "--clean"]
    return run_command(cmd, "PyInstaller Build")


def copy_build_to_dist(build_dir: str, dist_dir: str) -> bool:
    """Copy built executable to dist directory for installer."""
    try:
        # Create dist directory if it doesn't exist
        Path(dist_dir).mkdir(exist_ok=True)
        
        # Create build/app subdirectory for staging
        app_dir = os.path.join(build_dir, "app")
        Path(app_dir).mkdir(exist_ok=True)
        
        # Find the executable
        exe_path = os.path.join("dist", "RemoteTouchpad.exe")
        if not os.path.exists(exe_path):
            log(f"✗ Executable not found at {exe_path}", "red")
            return False
        
        # Copy all files from dist to build/app
        log(f"\n{'='*70}", "blue")
        log(f"  Staging files for installer", "blue")
        log(f"{'='*70}", "blue")
        
        for item in os.listdir("dist"):
            src = os.path.join("dist", item)
            dst = os.path.join(app_dir, item)
            
            if os.path.isdir(src):
                if os.path.exists(dst):
                    shutil.rmtree(dst)
                shutil.copytree(src, dst)
                print(f"  Copied directory: {item}/")
            else:
                shutil.copy2(src, dst)
                print(f"  Copied file: {item}")
        
        log(f"✓ Files staged for installer", "green")
        return True
    except Exception as e:
        log(f"✗ Failed to stage files: {e}", "red")
        return False


def build_nsis_installer(nsi_file: str) -> bool:
    """Build NSIS installer."""
    # Try to find makensis in common locations
    makensis_paths = [
        shutil.which("makensis"),  # Check PATH
        r"C:\Program Files\NSIS\makensis.exe",
        r"C:\Program Files (x86)\NSIS\makensis.exe",
    ]
    
    makensis = None
    for path in makensis_paths:
        if path and os.path.exists(path):
            makensis = path
            break
    
    if not makensis:
        log("\n✗ NSIS not found!", "yellow")
        log("  Download NSIS from: https://nsis.sourceforge.io/", "yellow")
        log("  Install it, then run this script again.", "yellow")
        return False
    
    cmd = [makensis, nsi_file]
    return run_command(cmd, "NSIS Installer Build")


def cleanup() -> None:
    """Clean up build artifacts."""
    log(f"\n{'='*70}", "blue")
    log(f"  Cleanup", "blue")
    log(f"{'='*70}", "blue")
    
    dirs_to_clean = ["build", "__pycache__"]
    for d in dirs_to_clean:
        if os.path.exists(d):
            log(f"  Removed: {d}/", "yellow")
            shutil.rmtree(d, ignore_errors=True)


def main():
    parser = argparse.ArgumentParser(
        description="Build Remote Touchpad installer"
    )
    parser.add_argument(
        "--exe",
        action="store_true",
        help="Build only the executable (skip NSIS installer)",
    )
    parser.add_argument(
        "--clean",
        action="store_true",
        help="Clean build artifacts before starting",
    )
    args = parser.parse_args()
    
    script_dir = os.path.dirname(os.path.abspath(__file__))
    os.chdir(script_dir)
    
    if args.clean:
        cleanup()
    
    # Step 1: Build PyInstaller executable
    log("\n" + "█" * 70, "green")
    log("█  Remote Touchpad - Build Installer", "green")
    log("█" * 70, "green")
    
    if not build_pyinstaller("build.spec"):
        log("\n✗ Build failed at PyInstaller step", "red")
        return 1
    
    # Step 2: Stage files for installer
    if not copy_build_to_dist("build", "dist"):
        log("\n✗ Build failed at file staging step", "red")
        return 1
    
    # Step 3: Build NSIS installer (if not --exe only)
    if not args.exe:
        if not build_nsis_installer("installer.nsi"):
            log("\n✗ Build failed at NSIS step (see above for NSIS installation)", "yellow")
            log("\nYou can still use the executable: dist/RemoteTouchpad.exe", "green")
            print()
            return 0
    
    # Success!
    log("\n" + "█" * 70, "green")
    log("█  ✓ Build completed successfully!", "green")
    log("█" * 70, "green")
    
    if args.exe:
        log("\n  Executable: dist/RemoteTouchpad.exe", "green")
    else:
        log("\n  Executable: dist/RemoteTouchpad.exe", "green")
        log("  Installer: dist/RemoteTouchpadSetup.exe", "green")
    
    return 0


if __name__ == "__main__":
    sys.exit(main())
