// Sign a locally built archive with the Sparkle Ed25519 key in a GitHub secret.
const fs = require('node:fs');
const crypto = require('node:crypto');
const [archive, output] = process.argv.slice(2);
if (!archive || !output || !process.env.SPARKLE_PRIVATE_KEY || !process.env.SPARKLE_PUBLIC_KEY) {
  throw new Error('Archive, output and signing configuration are required');
}
const raw = Buffer.from(process.env.SPARKLE_PRIVATE_KEY.trim(), 'base64');
if (![32, 64].includes(raw.length)) throw new Error('Unsupported Sparkle key format');
const prefix = Buffer.from('302e020100300506032b657004220420', 'hex');
const key = crypto.createPrivateKey({key: Buffer.concat([prefix, raw.subarray(0, 32)]), format: 'der', type: 'pkcs8'});
const pub = crypto.createPublicKey(key);
const derived = pub.export({format: 'der', type: 'spki'}).subarray(-32);
const expected = Buffer.from(process.env.SPARKLE_PUBLIC_KEY.trim(), 'base64');
if (expected.length !== 32 || !crypto.timingSafeEqual(derived, expected)) {
  throw new Error('Sparkle private key does not match SUPublicEDKey; release not published');
}
const data = fs.readFileSync(archive);
const signature = crypto.sign(null, data, key);
if (!crypto.verify(null, data, pub, signature)) throw new Error('Signature verification failed');
fs.writeFileSync(output, signature.toString('base64'));
