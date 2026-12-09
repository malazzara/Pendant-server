#!/bin/sh
# Xcode Cloud runs this right after cloning. The .xcodeproj isn't in git (XcodeGen makes it
# from project.yml), so generate it before Xcode Cloud looks for ios/Pendant.xcodeproj.
set -e
brew install xcodegen
cd "$CI_PRIMARY_REPOSITORY_PATH/ios"
xcodegen generate
