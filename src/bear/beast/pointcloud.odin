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

// Binary point cloud container matching the observed "IL Point Cloud" v1 wire
// format (docs/spec/04-job-output.md §4.3, little-endian):
//   [0..3]    u32 version = 1
//   [4..67]   char[64] "IL Point Cloud\0" (zero-padded)
//   [68..71]  u32 point_type = 7 (floatArrayPoint)
//   [72..163] reserved (92 zero bytes)
//   [164..167] u32 num_points
//   [168..171] u32 point_size = 32 + 4 * floats_per_point
//   [172..175] u32 attribute_count = 1
//   [176..215] attribute[0]: char[36] "values\0" + u32 floats_per_point
//   [216..]   num_points records of (pos[3f], index[u32], normal[3f], count[u32], values[count*f32])
IL_PC_VERSION         :: u32(1)
IL_PC_SIGNATURE       :: "IL Point Cloud"
IL_PC_TYPE_FLOAT_ARR  :: u32(7)
IL_PC_HEADER_SIZE     :: 176
IL_PC_ATTR_SIZE       :: 40
IL_PC_POINT_HDR_SIZE  :: 32

Point_Cloud_Record :: struct {
	index:    u32,
	position: baker.Vec3,
	normal:   baker.Vec3,
	floats:   []f32, // e.g. 12 floats for 4 RGB RNM coeffs, 27 for 9 RGB SH3 coeffs, 1 for vertex shadows
}

Parsed_Point_Cloud :: struct {
	version:          u32,
	point_type:       u32,
	floats_per_point: u32,
	records:          [dynamic]Point_Cloud_Record,
	storage:          [dynamic]f32,
}

parsed_point_cloud_destroy :: proc(pc: ^Parsed_Point_Cloud) {
	delete(pc.records)
	delete(pc.storage)
}

write_point_cloud_bin :: proc(path: string, floats_per_point: u32, records: []Point_Cloud_Record) -> bool {
	point_size := u32(IL_PC_POINT_HDR_SIZE) + floats_per_point * 4
	total_size := IL_PC_HEADER_SIZE + IL_PC_ATTR_SIZE + len(records) * int(point_size)
	buf := make([]u8, total_size)
	defer delete(buf)

	// Fixed 176-byte header
	endian.put_u32(buf[0:4], .Little, IL_PC_VERSION)
	copy(buf[4:4 + len(IL_PC_SIGNATURE)], IL_PC_SIGNATURE)
	endian.put_u32(buf[68:72], .Little, IL_PC_TYPE_FLOAT_ARR)
	endian.put_u32(buf[164:168], .Little, u32(len(records)))
	endian.put_u32(buf[168:172], .Little, point_size)
	endian.put_u32(buf[172:176], .Little, 1)

	// Attribute entry 0: "values" -> floats_per_point
	copy(buf[176:176 + len("values")], "values")
	endian.put_u32(buf[176 + 36:176 + 40], .Little, floats_per_point)

	// Point records
	off := IL_PC_HEADER_SIZE + IL_PC_ATTR_SIZE
	for rec in records {
		endian.put_f32(buf[off + 0:off + 4], .Little, rec.position.x)
		endian.put_f32(buf[off + 4:off + 8], .Little, rec.position.y)
		endian.put_f32(buf[off + 8:off + 12], .Little, rec.position.z)
		endian.put_u32(buf[off + 12:off + 16], .Little, rec.index)
		endian.put_f32(buf[off + 16:off + 20], .Little, rec.normal.x)
		endian.put_f32(buf[off + 20:off + 24], .Little, rec.normal.y)
		endian.put_f32(buf[off + 24:off + 28], .Little, rec.normal.z)
		endian.put_u32(buf[off + 28:off + 32], .Little, floats_per_point)
		off += IL_PC_POINT_HDR_SIZE
		for i in 0 ..< int(floats_per_point) {
			val := rec.floats[i] if i < len(rec.floats) else 0.0
			endian.put_f32(buf[off:off + 4], .Little, val)
			off += 4
		}
	}

	return os.write_entire_file(path, buf) == nil
}

// Reads a binary "IL Point Cloud" v1 float-array file back (used for validation and tests).
read_point_cloud_bin :: proc(data: []u8) -> (pc: Parsed_Point_Cloud, ok: bool) {
	if len(data) < IL_PC_HEADER_SIZE do return {}, false

	ver, vok := endian.get_u32(data[0:4], .Little)
	if !vok || ver > 1 do return {}, false
	sig := string(data[4:4 + len(IL_PC_SIGNATURE)])
	if sig != IL_PC_SIGNATURE || data[4 + len(IL_PC_SIGNATURE)] != 0 do return {}, false

	ptype, _ := endian.get_u32(data[68:72], .Little)
	if ptype != IL_PC_TYPE_FLOAT_ARR do return {}, false
	num_pts, _ := endian.get_u32(data[164:168], .Little)
	pt_size, _ := endian.get_u32(data[168:172], .Little)
	attr_cnt, _ := endian.get_u32(data[172:176], .Little)

	attr_end := IL_PC_HEADER_SIZE + int(attr_cnt) * IL_PC_ATTR_SIZE
	if len(data) < attr_end do return {}, false

	val_count: u32 = 0
	for a in 0 ..< int(attr_cnt) {
		base := IL_PC_HEADER_SIZE + a * IL_PC_ATTR_SIZE
		name_bytes := data[base:base + 36]
		nul := 0
		for nul < len(name_bytes) && name_bytes[nul] != 0 do nul += 1
		if string(name_bytes[:nul]) == "values" {
			val_count, _ = endian.get_u32(data[base + 36:base + 40], .Little)
			break
		}
	}
	if val_count == 0 do return {}, false
	expected_pt_size := u32(IL_PC_POINT_HDR_SIZE) + val_count * 4
	if pt_size != expected_pt_size do return {}, false
	if len(data) < attr_end + int(num_pts) * int(pt_size) do return {}, false

	pc.version = ver
	pc.point_type = ptype
	pc.floats_per_point = val_count
	reserve(&pc.records, int(num_pts))
	resize(&pc.storage, int(num_pts) * int(val_count))

	off := attr_end
	for i in 0 ..< int(num_pts) {
		px, _ := endian.get_f32(data[off + 0:off + 4], .Little)
		py, _ := endian.get_f32(data[off + 4:off + 8], .Little)
		pz, _ := endian.get_f32(data[off + 8:off + 12], .Little)
		idx, _ := endian.get_u32(data[off + 12:off + 16], .Little)
		nx, _ := endian.get_f32(data[off + 16:off + 20], .Little)
		ny, _ := endian.get_f32(data[off + 20:off + 24], .Little)
		nz, _ := endian.get_f32(data[off + 24:off + 28], .Little)
		cnt, _ := endian.get_u32(data[off + 28:off + 32], .Little)
		if cnt != val_count {
			parsed_point_cloud_destroy(&pc)
			return {}, false
		}
		off += IL_PC_POINT_HDR_SIZE
		base := i * int(val_count)
		for k in 0 ..< int(val_count) {
			v, _ := endian.get_f32(data[off:off + 4], .Little)
			pc.storage[base + k] = v
			off += 4
		}
		append(&pc.records, Point_Cloud_Record{
			index    = idx,
			position = {px, py, pz},
			normal   = {nx, ny, nz},
			floats   = pc.storage[base:base + int(val_count)],
		})
	}
	return pc, true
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
			normal   = points[i].normal,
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
			normal   = verts[i].normal,
			floats   = payload[base:base + 12],
		}
	}
	return write_point_cloud_bin(path, 12, recs)
}

// Writes baked per-vertex shadow factors to `<path>` (1 float per vertex).
write_vertex_shadow_pc :: proc(path: string, verts: []baker.Vertex, factors: []f32) -> bool {
	if len(verts) != len(factors) do return false
	recs := make([]Point_Cloud_Record, len(verts))
	defer delete(recs)

	for i in 0 ..< len(verts) {
		recs[i] = Point_Cloud_Record{
			index    = u32(i),
			position = verts[i].position,
			normal   = verts[i].normal,
			floats   = factors[i:i + 1],
		}
	}
	return write_point_cloud_bin(path, 1, recs)
}
