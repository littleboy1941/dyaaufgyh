#!/bin/bash
# Run inside an ephemeral GitHub runner only. No app, IPA, real profiles or login.
set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$GITHUB_REF" == refs/heads/goldagram/preflight-13.5 ]]
cache=/Users/Shared/goldagram-sim-cache
mkdir -p "$cache" build-input
pin=$(python3 -c 'import json; print(json.load(open("versions.json"))["bazel"])')
ver=${pin%:*}
[[ $(uname -m) == arm64 ]]
bazel="$PWD/build-input/bazel-$ver-darwin-arm64"
make=(python3 -u build-system/Make/Make.py --bazel="$bazel" --cacheDir="$cache")
config=(--configurationPath=build-system/appstore-configuration.json --xcodeManagedCodesigning)
core=//submodules/TelegramCore:TelegramCoreTests
case "$1" in
    shutdown)
        if [[ -x "$bazel" ]]; then
            # Only scratch outputs on this disposable runner. Leave --disk_cache intact.
            if [[ -L bazel-out ]] && (( $(df -k "$cache" | awk 'END {print $4}') < 7 * 1024 * 1024 )); then
                "$bazel" clean || echo '::warning::Cannot reclaim temporary Bazel output space'
            fi
            "$bazel" shutdown
        fi
        exit 0 ;;
    compile|ui)
        target=//Telegram:GoldagramPreflight
        if [[ "$1" == ui ]]; then target=//Telegram:TelegramUIFramework; fi
        exec "${make[@]}" build "${config[@]}" --configuration=debug_sim_arm64 --buildNumber=10000 \
            --target "$target" --continueOnError ;;
    core|tests)
        df -h /
        if [[ ! -s build-input/test-targets ]]; then
            echo '::error::No matching simulator runtime installed'
            exit 1
        fi
        if [[ "$1" == core ]]; then
            classes=$(python3 tools/ayu-preflight/check_tests.py --classes)
            [[ -n "$classes" ]]
            echo "Core test classes: $classes"
            exec "${make[@]}" test "${config[@]}" --target "$core" --testFilter "$classes"
        fi
        tests=()
        while read -r target; do
            if [[ "$target" != "$core" ]]; then tests+=(--target "$target"); fi
        done < build-input/test-targets
        [[ ${#tests[@]} == 16 ]]
        exec "${make[@]}" test "${config[@]}" "${tests[@]}" ;;
    prepare) ;;
    *) exit 2 ;;
esac
curl --retry 3 -fsSL -o "$bazel" "https://github.com/bazelbuild/bazel/releases/download/$ver/bazel-$ver-darwin-arm64"
echo "${pin#*:}  $bazel" | shasum -a 256 -c -
chmod +x "$bazel"
cat >> .bazelrc <<'EOF'

build --jobs=2
build --local_resources=cpu=HOST_CPUS-1
build --local_resources=memory=HOST_RAM*.5
build --worker_max_instances=1
build --//Telegram:disableProvisioningProfiles
build --//Telegram:disableExtensions
test --local_test_jobs=1
test --test_summary=detailed
EOF
# Check the actual device/runtime pair expected by xctestrunner. A runtime
# listed as available can still reject "simctl create" for an iPhone 17.
python3 - <<'PY'
from pathlib import Path
import subprocess,json
runtimes=json.loads(subprocess.check_output(['xcrun','simctl','list','runtimes','-j']))['runtimes']
versions={r['version'] for r in runtimes if r['isAvailable'] and r['name'].startswith('iOS ')
          and r['identifier']=='com.apple.CoreSimulator.SimRuntime.iOS-'+r['version'].replace('.','-')
          and int(r['version'].split('.')[0])>=26}
runtime=None
for v in sorted(versions,key=lambda v:tuple(map(int,v.split('.'))),reverse=True):
    identifier='com.apple.CoreSimulator.SimRuntime.iOS-'+v.replace('.','-')
    probe=subprocess.run(['xcrun','simctl','create','Preflight-Probe','iPhone 17',identifier],
                         text=True,capture_output=True,timeout=60)
    if probe.returncode:
        print('Simulator probe failed:',v,probe.stderr.strip()[:400])
        continue
    subprocess.run(['xcrun','simctl','delete',probe.stdout.strip()],check=True)
    runtime=v
    break
print('Simulator runtime:',runtime)
paths=[
'//submodules/TelegramCore:TelegramCoreTests',
'//Telegram/NotificationService:NotificationServiceTests',
'//submodules/SettingsUI:SettingsUITests',
'//submodules/ChatPresentationInterfaceState:ChatPresentationInterfaceStateTests',
'//submodules/ChatListUI:ChatListUITests',
'//submodules/TextFormat:TextFormatTests',
'//submodules/TranslateUI:TranslateUITests',
'//submodules/TelegramUI/Components/News/NewsFeedSupport:NewsFeedSupportTests',
'//submodules/TelegramUI/Components/Chat/ChatTextInputPanelNode:ChatTextInputPanelNodeTests',
]
for target in paths:
    pkg,name=target[2:].split(':')
    path=Path(pkg)/'BUILD'
    src=path.read_text()
    assert 'name = "' + name + '"' in src, target
    if runtime and runtime!='26.5':
        path.write_text(src.replace('os_version = "26.5"', 'os_version = "'+runtime+'"'))
with open('Telegram/BUILD','a') as f:
    f.write('\nfilegroup(name="GoldagramPreflight", testonly=True, srcs='+json.dumps(paths)+')\n')
if runtime:
    Path('build-input/test-targets').write_text('\n'.join(paths)+'\n')
PY
