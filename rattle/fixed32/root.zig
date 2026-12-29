// One unit charged per call. The account cannot be overdrawn.
pub fn debit(balance: u32) u32 {
    return balance -| 1;
}
