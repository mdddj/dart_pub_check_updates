const std = @import("std");
const pcu = @import("dart_pub_check_updates");

pub fn main(init: std.process.Init) !u8 {
    return pcu.runner.run(init);
}
