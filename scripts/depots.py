"""Select Metro sites and split the fleet using the expected work per depot."""
import csv

import numpy as np


def apportion(work, total):
    # Hamilton's largest remainders, breaking ties in depot order.
    shares = total * work / work.sum()
    counts = shares.astype(int)
    order = np.argsort(counts - shares, kind='stable')
    counts[order[:total - counts.sum()]] += 1
    if min(counts) < 1:
        raise ValueError('Insufficient work to assign every depot capacity')
    return counts


def write_depots(path, candidates, homes):
    coords = np.array([row[2:4] for row in candidates])
    costs = ((coords[:, None, :] - np.asarray(homes)) ** 2).sum(axis=2)
    # Greedily minimise summed squared distance. Revisit each site with
    # the other 19 fixed to let early choices move as coverage improves.
    nearest = costs.max(axis=0)
    sites = []
    for _ in range(20):
        site = np.minimum(nearest, costs).sum(axis=1).argmin()
        sites.append(site)
        nearest = np.minimum(nearest, costs[site])
    while True:
        previous = sites.copy()
        for i, site in enumerate(sites):
            nearest = costs[sites[:i] + sites[i+1:]].min(axis=0)
            scores = np.minimum(nearest, costs).sum(axis=1)
            if scores.min() < scores[site]:
                sites[i] = scores.argmin()
        if previous == sites:
            break

    sites.sort(key=lambda i: candidates[i][2])
    # With uniform demand, fixed speed and a common payload distribution,
    # both round-trip time and charger time scale with distance flown.
    distances = costs[sites]
    work = np.bincount(distances.argmin(axis=0), weights=np.sqrt(distances.min(axis=0)), minlength=len(sites))
    with path.open('w', newline='') as output:
        writer = csv.writer(output, lineterminator='\n')
        writer.writerow(('osm_type', 'osm_id', 'x_m', 'z_m', 'area_m2', 'aircraft', 'pads'))
        for i, aircraft, pads in zip(sites, apportion(work, 6000), apportion(work, 1000)):
            writer.writerow((*candidates[i], aircraft, pads))
