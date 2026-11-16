#version 460 core
#include <flutter/runtime_effect.glsl>

// Used with ImageFilter.shader in a BackdropFilter: the engine sets uSize and uTexture.
// No GLES y-flip here: unlike the SDK doc example, flipping sampled the wrong area on Linux/GLES (verified).
uniform vec2 uSize;
uniform float uBlock; // block size in physical pixels
uniform sampler2D uTexture;

out vec4 fragColor;

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec2 uv = (floor(p / uBlock) + 0.5) * uBlock / uSize;
  fragColor = texture(uTexture, uv);
}
