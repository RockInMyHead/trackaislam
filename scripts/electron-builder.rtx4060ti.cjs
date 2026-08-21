const pkg = require('../package.json');

module.exports = {
  ...pkg.build,
  appId: 'com.trackai.local.rtx4060ti',
  productName: 'TrackAI Local RTX 4060 Ti',
  win: {
    ...pkg.build.win,
    target: ['nsis', 'zip'],
  },
  nsis: {
    ...pkg.build.nsis,
    useZip: false,
    artifactName: 'TrackAI-Local-RTX4060Ti-Setup-${version}.${ext}',
  },
  extraMetadata: {
    trackaiLocalOnly: true,
    trackaiGpuProfile: 'rtx4060ti-16gb',
  },
};
