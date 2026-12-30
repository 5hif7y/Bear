// Point cloud XML (<actor>_dough.xml) parser and binary .pc container I/O.
// Specification reference: docs/spec/03-job-input.md §3.5 ("Probe point clouds"),
// docs/spec/04-job-output.md §4.3-4.4, and 06-open-questions.md #2.
package beast

import "../baker"
import "core:encoding/endian"
import "core:os"
import "core:strconv"
import "core:strings"

Dough_Point :: struct {
	position: baker.Vec3,
	normal:   baker.Vec3,
	index:    u32,
}

Dough_Cloud :: struct {
	version:     string,
	description: string,
	points:      [dynamic]Dough_Point,
}

dough_cloud_destroy :: proc(dc: ^Dough_Cloud) {
	delete(dc.version)
	delete(dc.description)
	delete(dc.points)
}

@(private = "file")
parse_vec3_text :: proc(s: string) -> baker.Vec3 {
	// Accepts space- or comma-separated floats: "x y z" or "x, y, z"
	cleaned := strings.clone(s, context.temp_allocator)
	for i in 0 ..< len(cleaned) {
		if cleaned[i] == ',' {
			(raw_data(cleaned))[i] = ' '
		}
	}
	fields := strings.fields(cleaned, context.temp_allocator)
	v: baker.Vec3
	if len(fields) >= 1 {
		if f, ok := strconv.parse_f32(fields[0]); ok do v.x = f
	}
	if len(fields) >= 2 {
		if f, ok := strconv.parse_f32(fields[1]); ok do v.y = f
	}
	if len(fields) >= 3 {
		if f, ok := strconv.parse_f32(fields[2]); ok do v.z = f
	}
	return v
}

// Parses `<actor>_dough.xml` (docs/spec/03-job-input.md).
parse_dough_xml :: proc(xml_text: string) -> Dough_Cloud {
	dc: Dough_Cloud
	if v, ok := extract_xml_tag_first(xml_text, "version"); ok {
		dc.version = strings.clone(v)
	}
	if v, ok := extract_xml_tag_first(xml_text, "description"); ok {
		dc.description = strings.clone(v)
	}

	rest := xml_text
	for {
		idx := strings.index(rest, "<doughPoint")
		if idx < 0 do break
		after := rest[idx + len("<doughPoint"):]
		end := strings.index(after, "</doughPoint>")
		if end < 0 do break
		block := after[:end]
		rest = after[end + len("</doughPoint>"):]

		pt: Dough_Point
		if p, ok := extract_xml_tag_first(block, "position"); ok {
			pt.position = parse_vec3_text(p)
		}
		if n, ok := extract_xml_tag_first(block, "normal"); ok {
			pt.normal = parse_vec3_text(n)
		}
		if ix, ok := extract_xml_tag_first(block, "index"); ok {
			if val, iok := strconv.parse_u64(ix); iok do pt.index = u32(val)
		}
		append(&dc.points, pt)
	}

	return dc
}

// Provisional binary point cloud container for Bear vertex & SH probe outputs.
// NOTE: Exact wire layout expected by ILPointCloudLib.dll is open question #2;
// this clean-room format stores magic "BPC1", point count, floats-per-point,
// per-point index + position + float payload so Bear's pipeline is complete and
// testable end-to-end, and only the serialiser needs swapping once #2 is closed.
BEAR_PC_MAGIC :: [4]u8{'B', 'P', 'C', '1'}

Point_Cloud_Record :: struct {
	index:    u32,
	position: baker.Vec3,
	floats:   []f32, // e.g. 12 floats for 4 RGB RNM coeffs, or 27 floats for 9 RGB SH3 coeffs
}

write_point_cloud_bin :: proc(path: string, floats_per_point: u32, records: []Point_Cloud_Record) -> bool {
	HEADER_SZ :: 12
	stride := 16 + int(floats_per_point) * 4 // index(4) + pos(12) + payload
	buf := make([]u8, HEADER_SZ + len(records) * stride)
	defer delete(buf)

	buf[0] = BEAR_PC_MAGIC[0]
	buf[1] = BEAR_PC_MAGIC[1]
	buf[2] = BEAR_PC_MAGIC[2]
	buf[3] = BEAR_PC_MAGIC[3]
	endian.put_u32(buf[4:8], .Little, u32(len(records)))
	endian.put_u32(buf[8:12], .Little, floats_per_point)

	off := HEADER_SZ
	for rec in records {
		endian.put_u32(buf[off + 0:off + 4], .Little, rec.index)
		endian.put_f32(buf[off + 4:off + 8], .Little, rec.position.x)
		endian.put_f32(buf[off + 8:off + 12], .Little, rec.position.y)
		endian.put_f32(buf[off + 12:off + 16], .Little, rec.position.z)
		off += 16
		for i in 0 ..< int(floats_per_point) {
			val := rec.floats[i] if i < len(rec.floats) else 0.0
			endian.put_f32(buf[off:off + 4], .Little, val)
			off += 4
		}
	}

	return os.write_entire_file(path, buf) == nil
}

// Writes baked SH3 probe results to `<path>` (27 floats per point: 9 RGB coefficients).
write_sh3_probes_pc :: proc(path: string, points: []Dough_Point, probes: []baker.SH3_RGB) -> bool {
	if len(points) != len(probes) do return false
	recs := make([]Point_Cloud_Record, len(points))
	payload := make([]f32, len(points) * 27)
	defer delete(recs)
	defer delete(payload)

	for i in 0 ..< len(points) {
		base := i * 27
		for k in 0 ..< 9 {
			payload[base + k * 3 + 0] = probes[i].c[k].x
			payload[base + k * 3 + 1] = probes[i].c[k].y
			payload[base + k * 3 + 2] = probes[i].c[k].z
		}
		recs[i] = Point_Cloud_Record{
			index    = points[i].index,
			position = points[i].position,
			floats   = payload[base:base + 27],
		}
	}
	return write_point_cloud_bin(path, 27, recs)
}

// Writes baked per-vertex RNM lightmap results to `<path>` (12 floats per vertex: 4 RGB coeffs).
write_vertex_rnm_pc :: proc(path: string, verts: []baker.Vertex, samples: []baker.RNM_Sample) -> bool {
	if len(verts) != len(samples) do return false
	recs := make([]Point_Cloud_Record, len(verts))
	payload := make([]f32, len(verts) * 12)
	defer delete(recs)
	defer delete(payload)

	for i in 0 ..< len(verts) {
		base := i * 12
		c := baker.rnm_coeffs(samples[i])
		for k in 0 ..< 4 {
			payload[base + k * 3 + 0] = c[k].x
			payload[base + k * 3 + 1] = c[k].y
			payload[base + k * 3 + 2] = c[k].z
		}
		recs[i] = Point_Cloud_Record{
			index    = u32(i),
			position = verts[i].position,
			floats   = payload[base:base + 12],
		}
	}
	return write_point_cloud_bin(path, 12, recs)
}
