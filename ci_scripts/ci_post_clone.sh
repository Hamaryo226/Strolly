#!/bin/sh
# Xcode Cloud: リポジトリを取ってきた直後に動く。
# SoundWalk.xcodeproj はリポジトリに入れず project.yml から xcodegen で作るので、ここで作る
# （作らないと「SoundWalk.xcodeproj does not exist at the root of the repository」で止まる）
set -eu

brew install xcodegen
cd "$CI_PRIMARY_REPOSITORY_PATH"
xcodegen generate
