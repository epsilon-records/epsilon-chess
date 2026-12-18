pub(crate) fn square(i: usize, white: bool) -> usize {
    i ^ if white { 56 } else { 7 }
}

pub(crate) fn name(i: usize) -> String {
    format!("{}{}", (b'a' + (i % 8) as u8) as char, i / 8 + 1)
}

#[test]
fn moves_from_either_seat_use_the_same_engine_coordinates() {
    for (white, from, to) in [(true, 52, 36), (false, 11, 27)] {
        assert_eq!(name(square(from, white)), "e2");
        assert_eq!(name(square(to, white)), "e4");
        for i in 0..64 {
            assert_eq!(square(square(i, white), white), i);
            assert_eq!(square(i, white), square(63 - i, !white));
        }
    }
}

pub(crate) fn destination(i: usize, x: f32, y: f32, white: bool) -> Option<usize> {
    let file = (i % 8) as i32 + (x / 72.).floor() as i32;
    let rank = (i / 8) as i32 + (y / 72.).floor() as i32;
    if !(0..8).contains(&file) || !(0..8).contains(&rank) {
        return None;
    }
    let target = (rank * 8 + file) as usize;
    (i != target).then(|| square(target, white))
}

#[test]
fn drag_is_local_to_the_origin_tile() {
    assert_eq!(destination(52, 36., -108., true), Some(28));
    assert_eq!(destination(11, 36., 180., false), Some(28));
    assert_eq!(destination(0, -1., 36., true), None);
    assert_eq!(destination(63, 72., 36., true), None);
    assert_eq!(destination(4, 36., 36., true), None);
}
