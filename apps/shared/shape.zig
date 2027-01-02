//! The corner every window of RyOS has. The window program cuts windows with it (`corner` in its style.zig); a program that
//! draws its own card, because it lies above all others, takes it from here.

/// In units.
pub const window = 12;
/// How a corner bends: 2 is a part of a circle, 3.3 is Apple's curve, which begins earlier and softer.
pub const curve = 3.3;
