#!/bin/bash
# ClamAwake 集成测试假引擎 stub（CLAMAWAKE_TEST_ENGINE_PATH + CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING=1）
# 忽略参数（App 仍按 create 1800 1169 --hold --mirror-main 传参）、常驻、SIGTERM/SIGINT 干净退出。
# 绝不创建虚拟屏、不调用 CoreGraphics/WindowServer —— 避免真实 vd-engine 的虚拟屏/ColorSync 泄漏。
trap 'exit 0' TERM INT
while true; do sleep 0.2; done
