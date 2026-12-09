// The public half of the "Wren Release" signing key (RSA 3072, SHA-1
// fingerprint B4:FA:8A:2B:E0:D4:CC:81:88:FA:99:1B:0F:9B:8C:C7:C4:49:F7:E0).
// The release job signs the update file with the private half, so only an
// update file from the Wren builds is believed. Made with:
//   openssl x509 -in cert.pem -noout -modulus
// If the signing certificate is ever replaced, copies with this key can no
// longer update themselves: people then download the new version once.

/// Modulus of the key, in hex.
const wrenUpdateKeyModulus =
  'cdf1e8993a56a511ec6eef65b5f1bd5a50576fcaa378308f7d8df2bd88f991f8'
  '57431c940ce6c99709c8e520690e9ef49af6712fbaae58421f1b23064b3bb28a'
  'bf634382042cd85fe1d876e317f1204f8ad99e79108d9a39153d724bf03d680b'
  '0a3d0b1558fae388c61f25f5059cac76800fa3794e7988c35eeb96cfc4d502b3'
  '5f7e4736fb84a5485f6e6b797290a0747de43e9c1e90d24bf208aa61d20a90bb'
  '4f3bc59347d31c5276b67a0b4849bc2ef7b035e55b7297f404ce21c05e3e1ad0'
  '8a89a3c19b33ac7e8145974a7e7ed92f061653982348ab7b053b60979a3f8a67'
  '6d717ec8ab0f99e49d401a685ada8d2de37d52b2efbc66f03329cb54f9acdeb3'
  'd61972341ffa1285d01032044d928d7e1cd058ca4d91599a6f7d1a3a8b4ed337'
  '2b40b55923b8a62299f017adc46293c1ddd38c11e74207e0c40601abf889de54'
  '686d613d51609d1083f0dc08907ce05ab75df0a9a6aa564a552e182759c764d7'
  'e0203bb77f9adf720dac6d6feb8e1c407371344cac388adf29629d9b57a4019d';

/// Exponent of the key.
const wrenUpdateKeyExponent = 65537;
