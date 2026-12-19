"""Prepare Core ML packages for local evaluation. Run from DuckSort/."""
import argparse
import hashlib
from pathlib import Path

import coremltools as ct
from coremltools.converters.mil import Builder as mb
import numpy as np
import onnx

# Only these graphs have been reviewed. Operator defaults below are specific
# to their attributes, including inference-only dropout and nearest resize.
HASHES = {
    "auraface": "a7933ea5330113b01c9b60351d8f4c33003f145d8470ac5f0e52ee2effe25c60",
    "sface": "0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79",
    "yunet": "8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4",
}


def operation(kind, x, args, attr):
    match kind:
        case "Sub":
            return mb.sub(x=x, y=args[0])
        case "Mul":
            return mb.mul(x=x, y=args[0])
        case "Conv":
            top, left, bottom, right = attr["pads"]
            return mb.conv(x=x, weight=args[0], bias=args[1] if len(args) > 1 else None,
                           strides=attr["strides"], groups=attr["group"],
                           pad_type="custom", pad=[top, bottom, left, right])
        case "BatchNormalization":
            gamma, beta, mean, variance = args
            scale = gamma / np.sqrt(variance + attr["epsilon"])
            if x.rank == 4:
                scale, mean, beta = [a.reshape(1, -1, 1, 1) for a in (scale, mean, beta)]
            return mb.add(x=mb.mul(x=x, y=scale), y=beta - mean * scale)
        case "PRelu":
            return mb.prelu(x=x, alpha=args[0].flatten())
        case "Dropout":
            return x
        case "Flatten":
            return mb.reshape(x=x, shape=[1, -1])
        case "Gemm":
            return mb.linear(x=x, weight=args[0], bias=args[1])
        case "Relu":
            return mb.relu(x=x)
        case "MaxPool":
            return mb.max_pool(x=x, pad_type="valid", kernel_sizes=attr["kernel_shape"], strides=attr["strides"])
        case "Resize":
            return mb.upsample_nearest_neighbor(x=x, scale_factor_height=int(args[1][2]),
                                                scale_factor_width=int(args[1][3]))
        case "Add":
            return mb.add(x=x, y=args[0])
        case "Transpose":
            return mb.transpose(x=x, perm=attr["perm"])
        case "Reshape":
            return mb.reshape(x=x, shape=args[0].astype(np.int32))
        case "Sigmoid":
            return mb.sigmoid(x=x)
        case _:
            raise ValueError(f"Unrecognized ONNX operator {kind}")


def convert(source, name, precision, *, detector_side=None):
    path = Path(".build", source + ".onnx")
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != HASHES[source]:
        raise ValueError(f"Unexpected SHA-256 for {path}. Check the model release.")
    graph = onnx.load_from_string(data).graph
    shape = (1, *(d.dim_value for d in graph.input[0].type.tensor_type.shape.dim[1:]))
    if detector_side is not None:
        # YuNet's output grids are inferred from its input at strides 8, 16 and 32.
        shape = (1, 3, detector_side, detector_side)
    names = ["embedding"] if source == "auraface" else [out.name for out in graph.output]

    @mb.program(input_specs=[mb.TensorSpec(shape=shape)], opset_version=ct.target.macOS14)
    def network(pixels):
        values = {w.name: onnx.numpy_helper.to_array(w) for w in graph.initializer}
        if source == "auraface":
            pixels = mb.real_div(x=mb.sub(x=pixels, y=127.5), y=127.5)
        values[graph.input[0].name] = pixels
        for node in graph.node:
            x, *args = [values[key] for key in node.input]
            attrs = {a.name: onnx.helper.get_attribute_value(a) for a in node.attribute}
            values[node.output[0]] = operation(node.op_type, x, args, attrs)
        return [mb.identity(x=values[out.name], name=key) for out, key in zip(graph.output, names, strict=True)]

    model = ct.convert(network, convert_to="mlprogram", minimum_deployment_target=ct.target.macOS14,
                       compute_precision=precision, skip_model_load=True,
                       inputs=[ct.TensorType(name="pixels", shape=shape, dtype=np.float32)],
                       outputs=[ct.TensorType(name=key, dtype=np.float32) for key in names])
    model.save(f".build/{name}.mlpackage")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__,
        epilog="Reads .build/{yunet,sface}.onnx and optional auraface.onnx. Replaces generated packages in .build.")
    parser.parse_args()
    try:
        convert("yunet", "YuNet", ct.precision.FLOAT32)
        convert("yunet", "YuNetHalf", ct.precision.FLOAT16)
        convert("yunet", "YuNet1280", ct.precision.FLOAT32, detector_side=1280)
        convert("sface", "SFace", ct.precision.FLOAT32)
        convert("sface", "SFaceHalf", ct.precision.FLOAT16)
        if Path(".build/auraface.onnx").exists():
            convert("auraface", "AuraFace", ct.precision.FLOAT32)
    except (OSError, ValueError) as error:
        parser.error(str(error))
