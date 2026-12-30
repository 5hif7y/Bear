// Radiosity Normal Mapping (RNM) basis, projection, and component-scale quantisation.
// Specification reference: docs/spec/04-job-output.md §4.1.
package baker

import "core:math"
import "core:math/linalg"

Vec2 :: [2]f32
Vec3 :: [3]f32

// Observed RNM basis vectors in tangent space (Z = surface normal).
// b0 = (0,          sqrt(2/3),  1/sqrt(3))
// b1 = (-1/sqrt(2), -1/sqrt(6), 1/sqrt(3))
// b2 = ( 1/sqrt(2), -1/sqrt(6), 1/sqrt(3))
SQRT_3     :: 1.7320508075688772
INV_SQRT_3 :: 0.5773502691896258
INV_SQRT_2 :: 0.7071067811865475
INV_SQRT_6 :: 0.4082482904638630
SQRT_2_3   :: 0.8164965809277260

@(rodata)
RNM_BASIS := [3]Vec3{
	{0.0,         SQRT_2_3,   INV_SQRT_3},
	{-INV_SQRT_2, -INV_SQRT_6, INV_SQRT_3},
	{INV_SQRT_2,  -INV_SQRT_6, INV_SQRT_3},
}

// Four-coefficient lightmap sample in linear radiance units:
//   dir[0..2]: directional irradiance projected onto RNM_BASIS
//   simple:    non-directional irradiance = (dir[0] + dir[1] + dir[2]) / sqrt(3)
RNM_Sample :: struct {
	dir:    [3]Vec3,
	simple: Vec3,
}

// Accumulates an incoming radiance contribution from a unit direction in tangent space
// (where tangent_dir.z >= 0 is above the surface normal).
// `radiance` is already weighted by any solid-angle / PDF factor (i.e. L * dOmega / pdf,
// WITHOUT the surface cosine; this function applies max(0, dot(tangent_dir, b_i))).
rnm_accumulate :: proc(acc: ^RNM_Sample, tangent_dir: Vec3, radiance: Vec3) {
	if tangent_dir.z <= 0.0 do return
	for i in 0 ..< 3 {
		w := linalg.dot(tangent_dir, RNM_BASIS[i])
		if w > 0.0 {
			acc.dir[i] += radiance * w
		}
	}
}

// Finalises an accumulated RNM sample by scaling directional coefficients by `inv_weight`
// (typically 1 / (pi * num_samples) or 1 / num_samples depending on integrator) and
// computing the observed 4th "simple" coefficient: (L0 + L1 + L2) / sqrt(3).
rnm_finalize :: proc(acc: ^RNM_Sample, scale: f32) {
	for i in 0 ..< 3 {
		acc.dir[i] *= scale
	}
	acc.simple = (acc.dir[0] + acc.dir[1] + acc.dir[2]) * INV_SQRT_3
}

// Returns all 4 coefficients as an array [4]Vec3 (0..2 directional, 3 simple).
rnm_coeffs :: proc(s: RNM_Sample) -> [4]Vec3 {
	return {s.dir[0], s.dir[1], s.dir[2], s.simple}
}

// Standard sRGB transfer functions (IEC 61966-2-1), matching the engine's
// sRGB -> linear(texel) * scale[i] decode rule (docs/spec/04-job-output.md §4.1).
linear_to_srgb_channel :: proc(x: f32) -> f32 {
	c := clamp(x, 0.0, 1.0)
	if c <= 0.0031308 {
		return 12.92 * c
	}
	return 1.055 * math.pow(c, 1.0 / 2.4) - 0.055
}

srgb_to_linear_channel :: proc(x: f32) -> f32 {
	c := clamp(x, 0.0, 1.0)
	if c <= 0.04045 {
		return c / 12.92
	}
	return math.pow((c + 0.055) / 1.055, 2.4)
}

linear_to_srgb_u8 :: proc(v: Vec3) -> [3]u8 {
	return {
		u8(math.round(linear_to_srgb_channel(v.x) * 255.0)),
		u8(math.round(linear_to_srgb_channel(v.y) * 255.0)),
		u8(math.round(linear_to_srgb_channel(v.z) * 255.0)),
	}
}

srgb_u8_to_linear :: proc(px: [3]u8) -> Vec3 {
	return {
		srgb_to_linear_channel(f32(px.x) / 255.0),
		srgb_to_linear_channel(f32(px.y) / 255.0),
		srgb_to_linear_channel(f32(px.z) / 255.0),
	}
}

// Computes per-component normalisation scales (max RGB per coefficient across all valid
// samples of a component). Never returns zero on any channel to avoid division by zero.
compute_component_scales :: proc(samples: []RNM_Sample, valid: []bool) -> [4]Vec3 {
	scales: [4]Vec3
	for idx in 0 ..< len(samples) {
		if len(valid) > 0 && !valid[idx] do continue
		c := rnm_coeffs(samples[idx])
		for k in 0 ..< 4 {
			scales[k].x = max(scales[k].x, c[k].x)
			scales[k].y = max(scales[k].y, c[k].y)
			scales[k].z = max(scales[k].z, c[k].z)
		}
	}
	MIN_SCALE :: f32(1e-6)
	for k in 0 ..< 4 {
		if scales[k].x < MIN_SCALE do scales[k].x = MIN_SCALE
		if scales[k].y < MIN_SCALE do scales[k].y = MIN_SCALE
		if scales[k].z < MIN_SCALE do scales[k].z = MIN_SCALE
	}
	return scales
}

// Quantises a linear coefficient using the component's per-coefficient scale into sRGB u8.
quantize_coeff :: proc(linear_val: Vec3, scale: Vec3) -> [3]u8 {
	norm := Vec3{
		linear_val.x / scale.x,
		linear_val.y / scale.y,
		linear_val.z / scale.z,
	}
	return linear_to_srgb_u8(norm)
}

// Decodes a quantised sRGB u8 texel back to linear radiance using the component's scale.
decode_coeff :: proc(px: [3]u8, scale: Vec3) -> Vec3 {
	return srgb_u8_to_linear(px) * scale
}
