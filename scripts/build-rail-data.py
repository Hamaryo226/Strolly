#!/usr/bin/env python3
"""国土数値情報の鉄道データ（N02）から、アプリに入れる線路の網（SoundWalk/Location/RailJapan.bin）を作る。

使い方:
  1. https://nlftp.mlit.go.jp/ksj/gml/datalist/KsjTmplt-N02-2024.html から N02-24_GML.zip を落として展開する
  2. python3 scripts/build-rail-data.py <展開したフォルダ>/UTF-8 SoundWalk/Location/RailJapan.bin

出典: 国土数値情報（鉄道データ）（国土交通省）。2020年以降のデータは CC BY 4.0。

形式（リトルエンディアン。読むのは BundledRailProvider）:
  "FNRAIL1\\0"
  u32 線路の数, u32 駅の数, u32 升目の数, u32 升目ごとの線路の番号の数
  升目: i32 緯度の番号, i32 経度の番号, u32 番号の始まり, u32 番号の数（緯度・経度の番号の順）
  升目ごとの線路の番号: u32
  線路の始まりの位置: u32 × (線路の数 + 1)（線路のバイト列の中の位置）
  駅: i32 緯度, i32 経度（1e5 倍）, u32 名前の始まり
  駅の名前: UTF-8（0 で終わる）の並び。始まりの位置は名前のバイト列の中
  線路のバイト列: 線路ごとに、点の数（varint）と、前の点との差（1e5 倍の緯度・経度。zigzag の varint）
"""
import json
import math
import struct
import sys

SCALE = 100_000
# 升目の大きさ（度）。日本ではおよそ 11km 四方。BundledRailProvider と同じ値にする
TILE_LAT = 0.1
TILE_LON = 0.125


def varint(n, out):
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return


def zigzag(n):
    return (n << 1) ^ (n >> 63)


def main(source, destination):
    sections = json.load(open(f"{source}/N02-24_RailroadSection.geojson", encoding="utf-8"))["features"]
    stations = json.load(open(f"{source}/N02-24_Station.geojson", encoding="utf-8"))["features"]

    lines = []
    for feature in sections:
        points = []
        for lon, lat in feature["geometry"]["coordinates"]:
            p = (round(lat * SCALE), round(lon * SCALE))
            if not points or points[-1] != p:
                points.append(p)
        if len(points) >= 2:
            lines.append(points)

    blob = bytearray()
    offsets = []
    tiles = {}
    for index, points in enumerate(lines):
        offsets.append(len(blob))
        varint(len(points), blob)
        prev = (0, 0)
        for p in points:
            varint(zigzag(p[0] - prev[0]), blob)
            varint(zigzag(p[1] - prev[1]), blob)
            prev = p
        # 線路が通る升目（点と点の間が長いこともあるので、隣の点との四角が触れる升目すべて）
        touched = set()
        for a, b in zip(points, points[1:]):
            y0 = math.floor(min(a[0], b[0]) / SCALE / TILE_LAT)
            y1 = math.floor(max(a[0], b[0]) / SCALE / TILE_LAT)
            x0 = math.floor(min(a[1], b[1]) / SCALE / TILE_LON)
            x1 = math.floor(max(a[1], b[1]) / SCALE / TILE_LON)
            for y in range(y0, y1 + 1):
                for x in range(x0, x1 + 1):
                    touched.add((y, x))
        for key in touched:
            tiles.setdefault(key, []).append(index)
    offsets.append(len(blob))

    # 駅は、ホームの線の真ん中の点
    station_rows = []
    names = bytearray()
    for feature in stations:
        coords = feature["geometry"]["coordinates"]
        lon, lat = coords[len(coords) // 2]
        station_rows.append((round(lat * SCALE), round(lon * SCALE), len(names)))
        names += (feature["properties"].get("N02_005") or "").encode("utf-8") + b"\0"

    keys = sorted(tiles)
    ids = []
    out = bytearray(b"FNRAIL1\0")
    out += struct.pack("<IIII", len(lines), len(station_rows), len(keys), sum(len(tiles[k]) for k in keys))
    for key in keys:
        out += struct.pack("<iiII", key[0], key[1], len(ids), len(tiles[key]))
        ids += tiles[key]
    out += struct.pack(f"<{len(ids)}I", *ids)
    out += struct.pack(f"<{len(offsets)}I", *offsets)
    for row in station_rows:
        out += struct.pack("<iiI", *row)
    out += names
    out += blob
    open(destination, "wb").write(out)
    print(f"{len(lines)} lines, {len(station_rows)} stations, {len(keys)} tiles, {len(out) // 1024} KB")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
