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
        if [[ -x "$bazel" ]]; then "$bazel" shutdown; fi
        exit 0 ;;
    compile)
        exec "${make[@]}" build "${config[@]}" --configuration=debug_sim_arm64 --buildNumber=10000 \
            --target //Telegram:GoldagramPreflight --continueOnError ;;
    core|tests)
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
# Select one available iOS runtime for the pinned test runners, preferring 26.5.
python3 - <<'PY'
from pathlib import Path
import subprocess,json
runtimes=json.loads(subprocess.check_output(['xcrun','simctl','list','runtimes','-j']))['runtimes']
versions=[r['version'] for r in runtimes if r['isAvailable'] and r['name'].startswith('iOS ') and int(r['version'].split('.')[0])>=26]
sdk=subprocess.check_output(['xcrun','--sdk','iphonesimulator','--show-sdk-version'],text=True).strip()
runtime=next((v for v in ('26.5',sdk) if v in versions),None)
if not runtime:
    runtime=max(versions,key=lambda v:tuple(map(int,v.split('.'))),default=None)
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
    f.write('\nfilegroup(name="GoldagramPreflight", testonly=True, srcs='+json.dumps([':TelegramUIFramework']+paths)+')\n')
if runtime:
    Path('build-input/test-targets').write_text('\n'.join(paths)+'\n')
PY
