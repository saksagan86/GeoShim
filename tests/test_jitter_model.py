"""Offline verification of the 0.6-metre correlated location jitter model."""
import math
import random
import statistics

def run(sigma=0.6, tau=8.0, count=30000):
    rng = random.Random(341)
    rho = math.exp(-1.0 / tau)
    noise = sigma * math.sqrt(1 - rho * rho)
    north, east = rng.gauss(0, sigma), rng.gauss(0, sigma)
    xs, ys, steps = [], [], []
    for _ in range(count):
        new_north = rho * north + rng.gauss(0, noise)
        new_east = rho * east + rng.gauss(0, noise)
        xs.append(new_north)
        ys.append(new_east)
        steps.append(math.hypot(new_north - north, new_east - east))
        north, east = new_north, new_east
    expected = sigma * math.sqrt(math.pi * (1.0 - rho))
    measured = statistics.mean(steps)
    assert abs(measured - expected) < 0.025, (measured, expected)
    assert abs(statistics.pstdev(xs) - sigma) < 0.025
    assert abs(statistics.pstdev(ys) - sigma) < 0.025
    print(f"0.6 m sigma: mean 1-second step {measured:.3f} m; expected {expected:.3f} m")

if __name__ == "__main__":
    run()
