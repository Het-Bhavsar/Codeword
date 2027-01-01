//! write_out MODEL.tzf silero_vad.onnx LANGUAGE NOTE.m4a
fn main() {
    let a: Vec<String> = std::env::args().collect();
    let at = std::time::Instant::now();
    let note = std::fs::read(&a[4]).unwrap();
    println!("{:?} in {:?}", mesh_voice::write_out(a[1].as_ref(), a[2].as_ref(), &a[3], &note), at.elapsed());
}
