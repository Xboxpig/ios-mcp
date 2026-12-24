#!/bin/sh
set -eu
cd "$(dirname "$0")"
sdk=${SDKROOT:-/var/jb/usr/share/SDKs/iPhoneOS.sdk}
app=build/Payload/Pilot.app
mkdir -p "$app"
clang -target arm64-apple-ios16.2 -isysroot "$sdk" -fobjc-arc -O2 -Wall -framework Foundation -framework UIKit -framework CoreGraphics -framework WebKit main.m KINWebBrowserViewController.m -o "$app/Pilot"
cp Info.plist Pilot60*.png dom.js home.html LICENSE.KIN "$app/"
ldid -Icom.local.PilotBrowser -Sentitlements.plist "$app/Pilot"
(cd build && rm -f Pilot.ipa && zip -qr Pilot.ipa Payload)
