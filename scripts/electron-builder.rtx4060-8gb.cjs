const pkg = require('../package.json');

module.exports = {
  ...pkg.build,
  appId: 'com.trackai.local.rtx4060-8gb',
  productName: 'TrackAI Local RTX 4060',
  nsis: {
    ...pkg.build.nsis,
    artifactName: 'TrackAI-Local-RTX4060-Setup-${version}.${ext}',
  },
  extraMetadata: {
    trackaiLocalOnly: true,
    trackaiGpuProfile: 'rtx4060-8gb',
  },
};
