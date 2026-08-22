const pkg = require('../package.json');

module.exports = {
  ...pkg.build,
  appId: 'com.trackai.local.rtx4060ti',
  productName: 'TrackAI Local RTX 4060 Ti',
  win: {
    ...pkg.build.win,
    // NSIS cannot reliably package the 6+ GiB bundled GPU runtime on CI or client
    // machines ("Error opening ZIP file"). Ship portable win-unpacked zip instead.
    target: ['zip'],
    artifactName: 'TrackAI-Local-RTX4060Ti-Portable-${version}.${ext}',
  },
  extraMetadata: {
    trackaiLocalOnly: true,
    trackaiGpuProfile: 'rtx4060ti-16gb',
  },
};
