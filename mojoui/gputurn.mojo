# mojoui.gputurn: one piece of work at a time on the tables that are on the graphics card.
#
# A sheet's GPU copy (omxcore's DeviceTable) is shared: the page's totals, its chart jobs and the questions asked in the
# background all read the same one, and the engine says that queries on it run from one thread at a time. Whoever asks the
# card takes the process's turn first and gives it back after. Nobody waits long: the CPU has the same answer, so the UI
# thread takes it there at once when the card is busy, and a job after WAIT_MS (D-12641).
#
#   if take_gpu_turn(ctl):       # False: the card is busy, ask the CPU
#       try: … give_gpu_turn()   # (both ways out give it back)
#       except e: give_gpu_turn(); …

from omxcore import JobCtl
from std.time import sleep
from mojoui.shared import count_add

comptime SLOT_GPU_TURN = 305  # mojoui.shared slot: how many hold or are asking for the turn (0: nobody)
comptime WAIT_MS = 250  # a job waits this long for the card before it takes the CPU


def take_gpu_turn(ctl: JobCtl = JobCtl(), however_long: Bool = False) raises -> Bool:
    """Takes the card for this thread: True, and give_gpu_turn() is owed. A plain call (no job) asks once; a job waits up
    to WAIT_MS, and raises when it is cancelled meanwhile. `however_long`: the answer must come from the card (tests)."""
    var tries = 0
    while True:
        if count_add(SLOT_GPU_TURN, 1) == 0:
            return True
        _ = count_add(SLOT_GPU_TURN, -1)
        ctl.check()
        if not however_long and (not ctl.active() or tries >= WAIT_MS):
            return False
        tries += 1
        sleep(0.001)


def give_gpu_turn():
    _ = count_add(SLOT_GPU_TURN, -1)
