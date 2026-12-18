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
