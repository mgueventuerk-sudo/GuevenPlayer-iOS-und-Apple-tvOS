#!/bin/sh
# Prüft TSSegmenter und StreamPlan ohne Xcode/Simulator. Aufruf im Repo-Wurzelordner: sh Tools/LogicCheck/run.sh
set -e
mkdir -p /tmp/logiccheck
swiftc -O Sources/TSSegmenter.swift Sources/StreamPlan.swift Tools/LogicCheck/main.swift -o /tmp/logiccheck/check
/tmp/logiccheck/check
