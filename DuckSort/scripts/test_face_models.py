"""Compare local Core ML packages against the original ONNX networks."""
import json
import unittest
from pathlib import Path

import coremltools as ct
import cv2
import numpy as np


class FaceModelTests(unittest.TestCase):
    @unittest.skipUnless(Path(".build/astronaut.png").exists(), "NASA fixture unavailable")
    def test_photo_inputs(self):
        photo = cv2.imread(".build/astronaut.png")
        self.assertEqual(photo.shape, (512, 512, 3))
        self.assertTrue(cv2.imwrite(".build/pair.png", np.hstack([photo, photo])))
        self.assertTrue(cv2.imwrite(".build/blank.png", np.zeros_like(photo)))

        # OpenCV FaceDetectorYN landmarks on the NASA fixture at 640 x 640.
        source = np.float32([[251.907, 131.386], [306.557, 131.210], [275.971, 159.036],
                             [254.942, 181.637], [302.995, 181.361]]) / 1.25
        target = np.float32([[38.2946, 51.6963], [73.5318, 51.5014], [56.0252, 71.7366],
                             [41.5493, 92.3655], [70.7299, 92.2041]])
        transform, _ = cv2.estimateAffinePartial2D(source, target, ransacReprojThreshold=20)
        aligned = cv2.warpAffine(photo, transform, (112, 112))
        rgb = cv2.dnn.blobFromImage(aligned, swapRB=True)
        for name in ["sface", "auraface"]:
            path = Path(".build", name + ".onnx")
            if name == "auraface" and not path.exists():
                continue
            net = cv2.dnn.readNetFromONNX(str(path))
            net.setInput((rgb - 127.5) / 127.5 if name == "auraface" else rgb)
            embedding = net.forward().flatten()
            self.assertTrue(np.isfinite(embedding).all())
            Path(".build", name + "-reference.json").write_text(json.dumps(embedding.tolist()))

    def test_inference(self):
        cases = [
            ("yunet", 640, ["YuNet", "YuNetHalf"]),
            ("yunet", 1280, ["YuNet1280"]),
            ("sface", 112, ["SFace", "SFaceHalf"]),
        ]
        if Path(".build/auraface.onnx").exists():
            cases.append(("auraface", 112, ["AuraFace"]))
        for name, side, variants in cases:
            net = cv2.dnn.readNetFromONNX(str(Path(".build", name + ".onnx")))
            for variant in variants:
                with self.subTest(variant=variant):
                    model = ct.models.MLModel(f".build/{variant}.mlpackage",
                                              compute_units=ct.ComputeUnit.CPU_ONLY)
                    for seed in range(3):
                        image = np.random.default_rng(seed).uniform(
                            0, 255, (1, 3, side, side)).astype(np.float32)
                        net.setInput((image - 127.5) / 127.5 if name == "auraface" else image)
                        names = net.getUnconnectedOutLayersNames()
                        outputs = net.forward(names)
                        actual = model.predict({"pixels": image})
                        for key, ref in zip(names, outputs, strict=True):
                            result = actual["embedding" if name == "auraface" else key]
                            self.assertEqual(result.shape, ref.shape)
                            if variant == "SFaceHalf":
                                a, b = result.flatten(), ref.flatten()
                                similarity = (a @ b) / (np.linalg.norm(a) * np.linalg.norm(b))
                                self.assertGreater(similarity, 0.999)
                            elif variant == "YuNetHalf":
                                # Scores are probabilities. Box and landmark offsets are in grid cells.
                                tolerance = 0.01 if key.startswith(("cls", "obj")) else 0.05
                                np.testing.assert_allclose(result, ref, atol=tolerance, rtol=0)
                            else:
                                np.testing.assert_allclose(result, ref, atol=0.001, rtol=0.001)


if __name__ == "__main__":
    unittest.main()
