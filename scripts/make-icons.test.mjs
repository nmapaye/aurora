import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import sharp from 'sharp';
import {
  ICON_OUTPUTS,
  darkIcon,
  generateIcons,
  lightIcon,
  tintedIcon,
} from './make-icons.mjs';

const execFileAsync = promisify(execFile);
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..');
const scriptPath = path.join(__dirname, 'make-icons.mjs');
const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

function parsePngHeader(buf) {
  assert.ok(buf.length >= 26, 'PNG buffer too short for IHDR');
  assert.equal(
    Buffer.compare(buf.subarray(0, 8), PNG_SIGNATURE),
    0,
    'Invalid PNG signature',
  );
  assert.equal(buf.subarray(12, 16).toString('ascii'), 'IHDR');
  return {
    width: buf.readUInt32BE(16),
    height: buf.readUInt32BE(20),
    bitDepth: buf[24],
    colorType: buf[25],
  };
}

async function decodeRgba(input) {
  return sharp(input).ensureAlpha().raw().toBuffer();
}

test('CLI entry point emits RGB primary Xcode icon with identical pixels and preserves other outputs', async () => {
  const tmpDir1 = await mkdtemp(path.join(os.tmpdir(), 'aurora-icons-test-'));
  const tmpDir2 = await mkdtemp(path.join(os.tmpdir(), 'aurora-icons-test-'));

  try {
    await execFileAsync(process.execPath, [scriptPath], { cwd: tmpDir1 });
    await execFileAsync(process.execPath, [scriptPath], { cwd: tmpDir2 });

    const expectedRgbaBySvg = new Map([
      [lightIcon, await decodeRgba(Buffer.from(lightIcon))],
      [darkIcon, await decodeRgba(Buffer.from(darkIcon))],
      [tintedIcon, await decodeRgba(Buffer.from(tintedIcon))],
    ]);

    for (const entry of ICON_OUTPUTS) {
      const file1 = path.join(tmpDir1, entry.path);
      const file2 = path.join(tmpDir2, entry.path);
      const buf1 = await readFile(file1);
      const buf2 = await readFile(file2);

      assert.equal(
        Buffer.compare(buf1, buf2),
        0,
        `Non-deterministic output across runs for ${entry.path}`,
      );

      const ihdr = parsePngHeader(buf1);
      assert.equal(ihdr.width, 1024, `${entry.path} width`);
      assert.equal(ihdr.height, 1024, `${entry.path} height`);
      assert.equal(ihdr.bitDepth, 8, `${entry.path} bitDepth`);

      const meta = await sharp(buf1).metadata();
      assert.equal(meta.width, 1024, `${entry.path} sharp width`);
      assert.equal(meta.height, 1024, `${entry.path} sharp height`);

      const rgba = await decodeRgba(buf1);
      assert.equal(
        Buffer.compare(rgba, expectedRgbaBySvg.get(entry.svg)),
        0,
        `Decoded RGBA mismatch for ${entry.path}`,
      );

      if (entry.path === 'Aurora/Assets.xcassets/AppIcon.appiconset/App-Icon-1024x1024@1x.png') {
        assert.equal(ihdr.colorType, 2, 'Primary Xcode icon must use PNG color type 2 (RGB)');
        assert.equal(meta.channels, 3, 'Primary Xcode icon must have 3 channels');
        assert.equal(meta.hasAlpha, false, 'Primary Xcode icon must have hasAlpha=false');

        const committedPrimary = await readFile(path.join(repoRoot, entry.path));
        const committedRgba = await decodeRgba(committedPrimary);
        assert.equal(
          Buffer.compare(rgba, committedRgba),
          0,
          'Primary Xcode icon decoded RGBA must match committed asset',
        );
      } else {
        assert.equal(ihdr.colorType, 6, `${entry.path} must remain PNG color type 6 (RGBA)`);
        assert.equal(meta.channels, 4, `${entry.path} must have 4 channels`);
        assert.equal(meta.hasAlpha, true, `${entry.path} must have hasAlpha=true`);
      }

      if (
        entry.path === 'assets/icons/ios-tinted.png' ||
        entry.path === 'Aurora/Assets.xcassets/AppIcon.appiconset/App-Icon-tinted-1024x1024@1x.png'
      ) {
        assert.equal(rgba[3], 0, `${entry.path} corner pixel (0, 0) must remain transparent`);
        let hasOpaquePixel = false;
        for (let i = 3; i < rgba.length; i += 4) {
          if (rgba[i] === 255) {
            hasOpaquePixel = true;
            break;
          }
        }
        assert.ok(hasOpaquePixel, `${entry.path} must retain opaque glyph pixels`);
      }

      if (
        entry.path === 'Aurora/Assets.xcassets/AppIcon.appiconset/App-Icon-dark-1024x1024@1x.png' ||
        entry.path === 'Aurora/Assets.xcassets/AppIcon.appiconset/App-Icon-tinted-1024x1024@1x.png'
      ) {
        const committed = await readFile(path.join(repoRoot, entry.path));
        assert.equal(
          Buffer.compare(buf1, committed),
          0,
          `${entry.path} must stay byte-for-byte identical to committed asset`,
        );
      }
    }
  } finally {
    await rm(tmpDir1, { recursive: true, force: true });
    await rm(tmpDir2, { recursive: true, force: true });
  }
});

test('generateIcons strips alpha only for opaque synthetic SVG outputs and preserves transparency otherwise', async () => {
  const tmpDir = await mkdtemp(path.join(os.tmpdir(), 'aurora-icons-test-'));
  const opaqueSvg =
    '<svg width="64" height="64" xmlns="http://www.w3.org/2000/svg">' +
    '<rect width="64" height="64" fill="#1E6B64"/>' +
    '<circle cx="32" cy="32" r="14" fill="#FFFDF8"/>' +
    '</svg>';
  const transparentSvg =
    '<svg width="64" height="64" xmlns="http://www.w3.org/2000/svg">' +
    '<circle cx="32" cy="32" r="14" fill="#FFFFFF"/>' +
    '</svg>';

  try {
    await generateIcons({
      rootDir: tmpDir,
      outputs: [
        { path: 'synthetic-opaque.png', svg: opaqueSvg, opaque: true },
        { path: 'synthetic-transparent.png', svg: transparentSvg, opaque: false },
      ],
    });

    const opaqueBuf = await readFile(path.join(tmpDir, 'synthetic-opaque.png'));
    const opaqueIhdr = parsePngHeader(opaqueBuf);
    const opaqueMeta = await sharp(opaqueBuf).metadata();
    assert.equal(opaqueIhdr.colorType, 2);
    assert.equal(opaqueMeta.hasAlpha, false);
    assert.equal(opaqueMeta.channels, 3);
    assert.equal(
      Buffer.compare(
        await decodeRgba(opaqueBuf),
        await decodeRgba(Buffer.from(opaqueSvg)),
      ),
      0,
    );

    const transBuf = await readFile(path.join(tmpDir, 'synthetic-transparent.png'));
    const transIhdr = parsePngHeader(transBuf);
    const transMeta = await sharp(transBuf).metadata();
    const transRgba = await decodeRgba(transBuf);
    assert.equal(transIhdr.colorType, 6);
    assert.equal(transMeta.hasAlpha, true);
    assert.equal(transMeta.channels, 4);
    assert.equal(transRgba[3], 0, 'corner (0, 0) must stay transparent');
    const centerAlphaOffset = (32 * 64 + 32) * 4 + 3;
    assert.equal(transRgba[centerAlphaOffset], 255, 'center (32, 32) must stay opaque');
  } finally {
    await rm(tmpDir, { recursive: true, force: true });
  }
});
