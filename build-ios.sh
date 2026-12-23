#!/bin/bash
set -e
mkdir -p www && cp index.html www/index.html
npm install
npx cap add ios
npx cap sync ios

# App-Symbol: Euro statt Capacitor-Standardsymbol (icon-ios.png liegt neben diesem Skript)
D=ios/App/App/Assets.xcassets/AppIcon.appiconset
if [ -f icon-ios.png ] && [ -f "$D/Contents.json" ]; then
  F=$(sed -n 's/.*"filename" *: *"\([^"]*\)".*/\1/p' "$D/Contents.json" | head -1)
  if [ -n "$F" ]; then cp icon-ios.png "$D/$F"; fi
fi

# Vollbild: Statusleiste ausblenden
PL=ios/App/App/Info.plist
PB=/usr/libexec/PlistBuddy
$PB -c "Set :UIStatusBarHidden true" "$PL" || $PB -c "Add :UIStatusBarHidden bool true" "$PL"
$PB -c "Set :UIViewControllerBasedStatusBarAppearance false" "$PL" || $PB -c "Add :UIViewControllerBasedStatusBarAppearance bool false" "$PL"

cd ios/App
if [ -d App.xcworkspace ]; then T="-workspace App.xcworkspace"; else T="-project App.xcodeproj"; fi
xcodebuild $T -scheme App -configuration Release -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/App.app Payload/
zip -qr Pocket-unsigned.ipa Payload
cd ../..
mkdir -p out
cp ios/App/Pocket-unsigned.ipa out/
