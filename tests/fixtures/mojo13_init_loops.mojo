# Mojo 1.3.0 destroys a field that was never filled in: two loops, one inside the other, use one field of a half-made
# struct, and the first assignment of another field after them runs its destructor first. Mojo 1.2.0 doesn't.
#   mojo run tests/fixtures/mojo13_init_loops.mojo
#   1.3.0: "destroyed 0" (or whatever lay in that memory), "made 1", "destroyed 1"        1.2.0: "made 1", "destroyed 1"
# scripts/init_loops.py finds this shape; when this file prints two lines again, that check can go.


struct Loud(Movable):
    var n: Int

    def __init__(out self, n: Int):
        self.n = n

    def __deinit__(deinit self):
        print("destroyed", self.n)


struct Holder(Movable):
    var total: Int
    var loud: Loud

    def __init__(out self, n: Int):
        self.total = 0
        for i in range(n):
            for k in range(n):
                self.total += i * k
        self.loud = Loud(1)


def main():
    var h = Holder(3)
    print("made", h.loud.n)
