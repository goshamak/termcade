// Chess silhouettes rasterized at 2×4 dots per terminal character.
// Light and dark armies also use different textures, independent of ANSI color.
const KING: [&str; 16] = [
    ".............",
    "......#......",
    "....#####....",
    "......#......",
    "......#......",
    "...#######...",
    "..#########..",
    "...#######...",
    "....#####....",
    "....#####....",
    "....#####....",
    "...#######...",
    "..#########..",
    "..#########..",
    ".###########.",
    ".............",
];
const QUEEN: [&str; 16] = [
    ".............",
    "...#..#..#...",
    ".#.#..#..#.#.",
    ".###.###.###.",
    ".###########.",
    "..#########..",
    "..#########..",
    "...#######...",
    "....#####....",
    ".....###.....",
    "....#####....",
    "...#######...",
    "..#########..",
    "..#########..",
    ".###########.",
    ".............",
];
const ROOK: [&str; 16] = [
    ".............",
    "..##..#..##..",
    "..##..#..##..",
    "..#########..",
    "..#########..",
    "...#######...",
    "....#####....",
    "....#####....",
    "....#####....",
    "....#####....",
    "....#####....",
    "...#######...",
    "..#########..",
    "..#########..",
    ".###########.",
    ".............",
];
const BISHOP: [&str; 16] = [
    ".............",
    "......#......",
    ".....###.....",
    "....##.##....",
    "...##.####...",
    "...#.#####...",
    "...#######...",
    "....#####....",
    ".....###.....",
    "....#####....",
    ".....###.....",
    "...#######...",
    "..#########..",
    "..#########..",
    ".###########.",
    ".............",
];
const KNIGHT: [&str; 16] = [
    ".............",
    "......##.....",
    ".....####....",
    "....#.####...",
    "...########..",
    "..#########..",
    ".#####.#####.",
    "..###..#####.",
    "......#####..",
    ".....######..",
    "....######...",
    "...#######...",
    "..#########..",
    "..#########..",
    ".###########.",
    ".............",
];
const PAWN: [&str; 16] = [
    ".............",
    ".............",
    ".............",
    ".....###.....",
    "....#####....",
    "....#####....",
    ".....###.....",
    "......#......",
    ".....###.....",
    ".....###.....",
    "....#####....",
    "...#######...",
    "...#######...",
    "..#########..",
    ".###########.",
    ".............",
];

pub fn sprite(piece: char, cols: usize, rows: usize) -> Option<Vec<String>> {
    if rows < 2 || cols < 4 {
        return None;
    }
    let shape = match piece {
        '♔' | '♚' => &KING,
        '♕' | '♛' => &QUEEN,
        '♖' | '♜' => &ROOK,
        '♗' | '♝' => &BISHOP,
        '♘' | '♞' => &KNIGHT,
        '♙' | '♟' => &PAWN,
        _ => return None,
    };
    let dark = matches!(piece, '♚'..='♟');
    let width = if cols >= 8 { cols - 2 } else { cols };
    let offset = (cols - width) / 2;
    let sample = |x: usize, y: usize| {
        let sx = ((x * 2 + 1) * 13) / (width * 4);
        let sy = ((y * 2 + 1) * 16) / (rows * 8);
        let filled = |x: usize, y: usize| shape[y].as_bytes()[x] == b'#';
        filled(sx, sy)
            && (!dark
                || sx == 0
                || sx == 12
                || sy == 0
                || sy == 15
                || !filled(sx - 1, sy)
                || !filled(sx + 1, sy)
                || !filled(sx, sy - 1)
                || !filled(sx, sy + 1)
                || (x + y).is_multiple_of(4))
    };
    Some(
        (0..rows)
            .map(|r| {
                (0..cols)
                    .map(|c| {
                        if !(offset..offset + width).contains(&c) {
                            return ' ';
                        }
                        let x = (c - offset) * 2;
                        let mut bits = 0;
                        for (dy, masks) in [[1, 8], [2, 16], [4, 32], [64, 128]].iter().enumerate()
                        {
                            for (dx, mask) in masks.iter().enumerate() {
                                if sample(x + dx, r * 4 + dy) {
                                    bits |= mask;
                                }
                            }
                        }
                        if bits == 0 {
                            ' '
                        } else {
                            char::from_u32(0x2800 + bits).unwrap()
                        }
                    })
                    .collect()
            })
            .collect(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    #[test]
    fn all_silhouettes_are_distinct_and_scale() {
        for shape in [KING, QUEEN, ROOK, BISHOP, KNIGHT, PAWN] {
            assert!(shape.iter().all(|row| row.len() == 13));
        }
        let pieces = "♔♕♖♗♘♙♚♛♜♝♞♟";
        for (w, h) in [(4, 2), (6, 3), (10, 5), (18, 9)] {
            let drawings: BTreeSet<_> = pieces
                .chars()
                .map(|ch| {
                    let art = sprite(ch, w, h).unwrap();
                    assert_eq!(art.len(), h);
                    assert!(art.iter().all(|line| line.chars().count() == w));
                    assert!(art.iter().filter(|line| !line.trim().is_empty()).count() >= 2);
                    art
                })
                .collect();
            assert_eq!(drawings.len(), 12, "colliding silhouettes at {w}×{h}");
        }
        assert_eq!(sprite('♚', 4, 1), None);
    }
}
