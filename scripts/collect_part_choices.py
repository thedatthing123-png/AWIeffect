"""Collect an independent CPU comparison using the ONNX conversion.
Usage: python -B scripts/collect_part_choices.py | python -B scripts/train_part_choices.py
Dependencies and model hashes are shared with train_part_edges.py. No photos saved.
"""
import json
from pathlib import Path
from train_part_edges import (cv2, np, CASES, PHOTOS, SHARD, SHARD_SHA, fetch,
                              session, ENC, DEC, ZipFile, io)


def encode(image, model):
    scale = 1024 / max(image.shape[:2])
    h, w = (int(n * scale + .5) for n in image.shape[:2])
    raw = cv2.resize(image[:, :, ::-1], (w, h)).astype(np.float32)
    raw -= np.array([123.675, 116.28, 103.53], np.float32)
    raw /= np.array([58.395, 57.12, 57.375], np.float32)
    tensor = np.zeros((1, 3, 1024, 1024), np.float32)
    tensor[0, :, :h, :w] = raw.transpose(2, 0, 1)
    return model.run(None, {"image": tensor})[0], w, h


def sample(field, x, y):
    x, y = np.clip(x, 0, 255), np.clip(y, 0, 255)
    i, j = x.astype(int), y.astype(int)
    u, v = x - i, y - j
    cols = field[:, i] * (1-u) + field[:, np.minimum(i+1, 255)] * u
    return cols[j] * (1-v[:, None]) + cols[np.minimum(j+1, 255)] * v[:, None]


def prompt(row, group):
    a, b, c, d = row['bounds']
    w, h = row['maskSize']
    p = .05 if group == 'standard' else .2
    dx, dy = (c-a)*p, (d-b)*p
    x0, y0, x1, y1 = (a-dx)/w, (b-dy)/h, (c+dx)/w, (d+dy)/h
    marks = [((np.array(row['deep' if group == 'standard' else 'hard']) + .5) / [w, h]).tolist()]
    if row['negative'] and group != 'standard':
        x, y = (np.array(row['negative'])+.5) / [w, h]
        x0, y0, x1, y1 = min(x0,x-.03), min(y0,y-.03), max(x1,x+.03), max(y1,y+.03)
        if group == 'corrected':
            marks.append([x, y])
    return marks, [max(0,x0), max(0,y0), min(1,x1), min(1,y1)]


def features(raw, box, score):
    h, w = raw.shape
    a, b, c, d = box * np.array([w,h,w,h])
    binary = (raw > 0).astype(np.uint8)
    area = max(1, binary.sum())
    x, y, width, height = cv2.boundingRect(binary)
    extent = max(1, width*height)
    joint = max(0,min(x+width,c)-max(x,a)) * max(0,min(y+height,d)-max(y,b))
    target = max(1,(c-a)*(d-b))
    ix, iy, ex, ey = np.ceil(np.array([a,b,c,d])-.5).astype(int)
    inside = binary[iy:ey,ix:ex].sum()
    cross = cv2.getStructuringElement(cv2.MORPH_CROSS, (3,3))
    core = cv2.erode(binary, cross, borderValue=0).sum()
    return [float(score), float((raw >= 1).sum()/max(1,(raw >= -1).sum())), float(inside/area),
            float(joint/max(1,target+extent-joint)),float(inside/target),float(area/extent),
            float(1-core/area)]


def collect(row, archive, encoder, decoder):
    jpg = fetch(PHOTOS+row['id']+'.jpg',row['photoSHA256'],2_000_000)
    image = cv2.imdecode(np.frombuffer(jpg,'u1'),1)
    truth = cv2.imdecode(np.frombuffer(archive.read(row['maskFile']),'u1'),0)
    embedding, w, h = encode(image, encoder)
    width, height = max(1,(w+2)//4), max(1,(h+2)//4)
    truth = cv2.resize(truth, (width,height), interpolation=cv2.INTER_NEAREST_EXACT) >= 128
    for group in ('standard','hard','corrected'):
        if group == 'corrected' and not row['negative']:
            continue
        marks, box = prompt(row, group)
        tokens = (np.array(marks+[box[:2],box[2:]]) * [w,h]).astype('f')
        tags = [1]+[0]*(len(marks)-1)+[2,3]
        scores, low = decoder.run(["iou_predictions", "low_res_masks"], {
            "image_embeddings": embedding, "point_coords": tokens[None],
            "point_labels": np.array([tags], np.float32),
            "mask_input": np.zeros((1,1,256,256), np.float32),
            "has_mask_input": np.zeros(1,np.float32),
            "orig_im_size": np.array([height,width],np.float32)})
        base=dict(id=row['id'], split=row.get('split','audit'), group=group)
        found = False
        for k in (1,2,3):
            if not all(sample(low[0,k], np.array([x*w/4-.5]), np.array([y*h/4-.5]))[0,0]
                       * (1 if i == 0 else -1) > 0 for i,(x,y) in enumerate(marks)):
                continue
            raw = sample(low[0,k], (np.arange(width)+.5)*w/(4*width)-.5,
                         (np.arange(height)+.5)*h/(4*height)-.5)
            values = features(raw, box, scores[0,k])
            if not values[2]:
                continue
            found=True
            selected = raw > 0
            iou = float((truth & selected).sum()/max(1,(truth | selected).sum()))
            yield dict(**base, index=k-1, values=values, iou=iou)
        if not found:
            yield dict(**base, index=-1, values=[], iou=0)


def main():
    rows=json.loads(Path(__file__).with_name("prompt_calibration.json").read_text(encoding="utf8"))+CASES
    enc, dec = session("encoder", ENC), session("decoder", DEC)
    with ZipFile(io.BytesIO(fetch(SHARD, SHARD_SHA, 4_000_000))) as archive:
        data = [entry for row in rows for entry in collect(row, archive, enc, dec)]
    print(json.dumps(data))


if __name__ == '__main__':
    main()
