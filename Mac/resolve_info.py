# Reports DaVinci Resolve's current timeline settings and playhead timecode to Displayit, one JSON line whenever they change.
# Uses Resolve's own scripting library. Talking to Resolve from another app needs DaVinci Resolve Studio
# with Preferences > System > General > External scripting using: Local.
import importlib.machinery
import importlib.util
import json
import os
import time

LIB = "/Applications/DaVinci Resolve/DaVinci Resolve.app/Contents/Libraries/Fusion/fusionscript.so"


def load():
    loader = importlib.machinery.ExtensionFileLoader("fusionscript", LIB)
    spec = importlib.util.spec_from_loader("fusionscript", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def read(resolve):
    project = resolve.GetProjectManager().GetCurrentProject()
    if not project:
        return {"state": "no project"}
    timeline = project.GetCurrentTimeline()
    source = timeline or project
    info = {
        "state": "ok",
        "project": project.GetName(),
        "timeline": timeline.GetName() if timeline else None,
        "width": int(source.GetSetting("timelineResolutionWidth") or 0),
        "height": int(source.GetSetting("timelineResolutionHeight") or 0),
    }
    try:
        info["fps"] = float(source.GetSetting("timelineFrameRate") or 0)
    except ValueError:
        info["fps"] = 0
    if timeline:
        try:
            info["timecode"] = timeline.GetCurrentTimecode() or ""
        except Exception:
            pass
    return info


def main():
    try:
        bmd = load()
    except Exception as error:  # Resolve isn't installed where expected
        print(json.dumps({"state": "missing", "error": str(error)}), flush=True)
        return
    last = None
    resolve = None
    while True:
        try:
            if resolve is None:
                resolve = bmd.scriptapp("Resolve")
            info = read(resolve) if resolve else {"state": "not connected"}
        except Exception as error:
            resolve = None
            info = {"state": "not connected", "error": str(error)}
        if info != last:
            print(json.dumps(info), flush=True)
            last = info
        time.sleep(0.2 if resolve else 3)
        if os.getppid() == 1:  # Displayit quit
            return


if __name__ == "__main__":
    main()
