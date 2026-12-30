#!/usr/bin/env python3
"""Check that the Vulkan draw path uses the tested fan conversion."""
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "ThirdParty/Cytrus/video_core"
source = (root / "renderer_vulkan/vk_rasterizer.cpp").read_text(encoding="utf8")

batch = source.split("bool RasterizerVulkan::AccelerateDrawBatch(", 1)[1].split("\n}\n", 1)[0]
draw = source.split("bool RasterizerVulkan::AccelerateDrawBatchInternal(", 1)[1].split("\n}\n", 1)[0]
fan = source.split("void RasterizerVulkan::SetupFanIndexArray(", 1)[1].split("\n}\n", 1)[0]
assert "!instance.IsTriangleFanSupported()" in batch, "Native fans must stay native"
assert "!TriangleFan::CanConvert(" in batch and "fan_as_list ? TriangleTopology::List" in batch
# The software fallback needs the draw untouched, so decide before any upload.
assert batch.index("CanConvert(") < batch.index("SetupVertexArray()")
assert "SetupFanIndexArray(is_indexed)" in draw and "is_indexed || fan_as_list" in draw
assert "fan_as_list ? TriangleFan::ListIndexCount(" in draw
assert "is_indexed ? -static_cast<s32>(vertex_info.vs_input_index_min) : 0" in draw
assert "NeedsWideIndices(max_index)" in fan and fan.count("TriangleFan::WriteList(") == 2
pipeline = (root / "renderer_vulkan/vk_graphics_pipeline.cpp").read_text(encoding="utf8")
assert ".primitiveRestartEnable = false" in pipeline
print("PASS: triangle fans reach the hardware vertex shader as lists")
