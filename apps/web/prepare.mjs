import { copyFileSync } from 'node:fs'
const resources = '../../EdiMarp/Resources/'
copyFileSync(resources + 'Web/engine.js', 'public/engine.js')
copyFileSync(resources + 'Assets.xcassets/AppIcon.appiconset/icon_256.png', 'public/icon.png')
