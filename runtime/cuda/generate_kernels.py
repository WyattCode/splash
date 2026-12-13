#!/usr/bin/env python3
"""Turns runtime/metal/kernels sources into the CUDA backend's kernels.

Each source is preprocessed, a `__global__` entry is written for every
`kernel void` in it, which computes the thread positions Metal's attributes
name, and the result is embedded in a C++ file that cuda/MetalKernels.cpp
compiles with NVRTC when a dispatch first names a kernel of it. The Metal
source states what a kernel does, but for the kernels written for CUDA
(runtime/cuda/kernels), which take the place of the Metal ones of their names.

usage: generate_kernels.py RUNTIME_DIR OUTPUT.cpp SOURCE.metal ...
"""

import re
import subprocess
import sys
import tempfile
from pathlib import Path

# A position attribute as (x, y, z) expressions.
LINEAR = "(threadIdx.x + blockDim.x * (threadIdx.y + blockDim.y * threadIdx.z))"
POSITIONS = {
    "thread_position_in_grid": tuple(
        f"(blockIdx.{a} * blockDim.{a} + threadIdx.{a})" for a in "xyz"
    ),
    "threadgroup_position_in_grid": ("blockIdx.x", "blockIdx.y", "blockIdx.z"),
    "thread_position_in_threadgroup": ("threadIdx.x", "threadIdx.y", "threadIdx.z"),
    "threads_per_threadgroup": ("blockDim.x", "blockDim.y", "blockDim.z"),
    "threadgroups_per_grid": ("gridDim.x", "gridDim.y", "gridDim.z"),
    "threads_per_grid": tuple(f"(gridDim.{a} * blockDim.{a})" for a in "xyz"),
    "thread_index_in_threadgroup": (LINEAR, "0", "0"),
    "thread_index_in_simdgroup": (f"({LINEAR} % 32)", "0", "0"),
    "simdgroup_index_in_threadgroup": (f"({LINEAR} / 32)", "0", "0"),
}


def threadgroup_variables(text):
    """`threadgroup T name...;` declares shared memory; `threadgroup T *`
    only names the space a pointer points into."""

    def rewrite(match):
        return match.group(0) if "*" in match.group(1) else "__shared__ " + match.group(1)

    return re.sub(r"(?<![\w(,<] )(?<![\w(,<])\bthreadgroup\s+([^;=\[()]*)(?=[;\[])", rewrite, text)


def function_constants(text):
    """`constant T name [[function_constant(i)]];` takes the dispatch's i-th
    constant, which the runtime defines as SPLASH_CONSTANT_i."""
    indices = {}

    def declare(match):
        kind, name, index = match.groups()
        indices[name] = index
        return f"constant {kind} {name} = {kind}(SPLASH_CONSTANT_{index});"

    text = re.sub(r"constant\s+(\w+)\s+(\w+)\s*\[\[function_constant\((\d+)\)\]\]\s*;", declare, text)
    for name, index in indices.items():
        text = re.sub(rf"is_function_constant_defined\(\s*{name}\s*\)", f"SPLASH_DEFINED_{index}", text)
    return text


def split_parameters(text):
    parts, depth, start = [], 0, 0
    for at, byte in enumerate(text):
        if byte in "<([":
            depth += 1
        elif byte in ">)]":
            depth -= 1
        elif byte == "," and not depth:
            parts.append(text[start:at])
            start = at + 1
    parts.append(text[start:])
    return [part.strip() for part in parts if part.strip()]


def constant_index(text):
    """A binding index as Metal allows it written: sums of numbers, as macros
    expand to."""
    return sum(int(term) for term in text.split("+"))


def entry(name, parameters, call=None):
    """The entry of kernel `name`, which calls `call`: its C++ text and its
    (binding index, kind)s in parameter order. None for a kernel this does not
    launch."""
    declared, passed, slots = [], [], []
    for parameter in split_parameters(parameters):
        match = re.fullmatch(r"(.*?)(\w+)\s*\[\[\s*(\w+)\s*(?:\(([\d\s+*]+)\))?\s*\]\]", parameter, re.S)
        if not match:
            return None
        kind, variable, attribute, index = match.groups()
        kind = " ".join(kind.split())
        if attribute == "buffer":
            if kind.endswith("&"):
                value = re.sub(r"\b(constant|device)\b", "", kind[:-1])
                declared.append(f"{value.strip()} {variable}")
                slots.append((constant_index(index), "Bytes"))
            else:
                declared.append(f"{kind} {variable}")
                slots.append((constant_index(index), "Table" if kind.startswith("constant ulong") else "Buffer"))
            passed.append(variable)
        elif attribute in POSITIONS:
            x, y, z = POSITIONS[attribute]
            width = re.fullmatch(r"(uint|ushort)([23]?)", kind)
            if not width:
                return None
            values = (x, y, z)[: int(width.group(2) or 1)]
            passed.append(f"{kind}({', '.join(f'{width.group(1)}({v})' for v in values)})")
        else:
            return None
    code = (
        f'extern "C" __global__ void splash_{name}({", ".join(declared)}) {{\n'
        f"  {call or name}({', '.join(passed)});\n}}\n"
    )
    return code, slots


def closing(text, at, opened, closed):
    """The index past the `closed` that ends the group `at` is inside of."""
    depth = 1
    while depth:
        depth += {opened: 1, closed: -1}.get(text[at], 0)
        at += 1
    return at


def template_definitions(text):
    """Every `template <...> kernel void name(...)`: its template parameters
    and its function parameters, by name."""
    found = {}
    for match in re.finditer(r"\btemplate\s*<", text):
        head = closing(text, match.end(), "<", ">")
        kernel = re.compile(r"\s*(?:\[\[[^\]]*\]\]\s*)?kernel\s+void\s+(\w+)\s*\(").match(text, head)
        if kernel:
            tail = closing(text, kernel.end(), "(", ")")
            found[kernel.group(1)] = (text[match.end() : head - 1], text[kernel.end() : tail - 1])
    return found


def instantiations(text):
    """An entry for each `template [[host_name("x")]] kernel T f<...>`, T void or
    an alias of the function's type: the definition's parameters, its template
    parameters declared in a namespace."""
    definitions = template_definitions(text)
    pattern = r'template\s*\[\[\s*host_name\s*\(((?:\s*"[^"]*")+)\s*\)\s*\]\]\s*kernel\s+\w+(?:\s*<[^;()]*?>)?\s+(\w+)\s*<'
    for match in re.finditer(pattern, text):
        name = "".join(re.findall(r'"([^"]*)"', match.group(1)))
        function = match.group(2)
        if function not in definitions:
            continue
        template, parameters = definitions[function]
        arguments = split_parameters(text[match.end() : closing(text, match.end(), "<", ">") - 1])
        declarations, names = [], []
        for position, parameter in enumerate(split_parameters(template)):
            declared, _, default = (part.strip() for part in parameter.partition("="))
            kind, variable = declared.rsplit(None, 1)
            value = arguments[position] if position < len(arguments) else default
            if kind in ("class", "typename"):
                declarations.append(f"using {variable} = {value};")
            else:
                declarations.append(f"constexpr {kind} {variable} = {value};")
            names.append(variable)
        made = entry(name, parameters, f"{function}<{', '.join(names)}>")
        if made:
            code, slots = made
            body = " ".join(declarations)
            yield name, f"namespace splash_of_{name} {{ {body}\n{code}}}\n", slots
        else:
            yield name, None, None


def kernels(text):
    """(name, entry code, slots) of every kernel, code None where it cannot be
    launched."""
    for match in re.finditer(r"(?<![\w])kernel\s+void\s+(\w+)\s*\(", text):
        if re.search(r"template\s*<[^;{}]*>\s*(\[\[[^\]]*\]\]\s*)?$", text[: match.start()]):
            continue  # a template: instantiations() launches it
        parameters = text[match.end() : closing(text, match.end(), "(", ")") - 1]
        made = entry(match.group(1), parameters)
        yield (match.group(1), *(made or (None, None)))
    yield from instantiations(text)


def without_tensor_ops(text):
    """Functions that use the parts of Metal's tensor operations the shim has
    not (cooperative input tensors, on kernels for Apple's newest GPUs) trap:
    the engine is not to choose them here."""
    # A tensor declared inline is a tensor here; `tensor` itself is a function.
    text = re.sub(r"\btensor<([^,<>]+),\s*dextents<int,\s*2>,\s*tensor_inline>", r"msl_tensor<\1>", text)
    words = ["get_left_input_cooperative_tensor", "get_right_input_cooperative_tensor"]
    # An alias of them goes with its template clause.
    aliases = r"(?:\btemplate\s*<[^<>;{}]*>\s*)?\busing\s+(\w+)\s*=[^;{}]*\bmatmul2d\b[^;{}]*;"
    words += re.findall(aliases, text)
    text = re.sub(aliases, "", text)
    uses = r"\b(" + "|".join(words) + r")\b"
    spans, blocks = [], []  # open blocks as (is a function body, start)
    for match in re.finditer(r"[{}]", text):
        at = match.start()
        if match.group() == "{":
            head = text[max(text.rfind(";", 0, at), text.rfind("}", 0, at), text.rfind("{", 0, at)) + 1 : at]
            inside = any(function for function, _ in blocks)
            function = not inside and re.search(r"\)\s*(const\s*)?$", head) is not None
            blocks.append((function, at))
        else:
            function, start = blocks.pop()
            if function and re.search(uses, text[start:at]):
                spans.append((start, at + 1))
    for start, end in reversed(spans):
        text = text[:start] + "{ __trap(); }" + text[end:]
    return text


def apart(text):
    """`text` without its concrete kernels and explicit instantiations, and the
    concrete ones' definitions by name. A kernel's program is the rest with its
    own definition, so no program compiles another's code."""
    spans, definitions = [], {}
    for match in re.finditer(r"(?<![\w])kernel\s+void\s+(\w+)\s*\(", text):
        start = match.start()
        before = text[: start]
        if re.search(r"template\s*<[^;{}]*>\s*(\[\[[^\]]*\]\]\s*)?$", before):
            continue
        if re.search(r"template\s*\[\[[^;{}]*$", before):
            continue  # an explicit instantiation, removed below
        attributes = re.search(r"(\[\[[^\]]*\]\]\s*)+$", before)
        if attributes:
            start = attributes.start()
        after = closing(text, match.end(), "(", ")")
        body = text.index("{", after)
        end = closing(text, body + 1, "{", "}")
        definitions[match.group(1)] = text[start:end] + "\n"
        spans.append((start, end))
    for match in re.finditer(r"\btemplate\s*(?=\[\[\s*host_name)", text):
        spans.append((match.start(), text.index(";", match.end()) + 1))
    for start, end in sorted(spans, reverse=True):
        text = text[:start] + text[end:]
    return text, definitions


def preprocess(runtime, stubs, source):
    return subprocess.run(
        ["g++", "-E", "-P", "-x", "c++", "-nostdinc", "-D__METAL_VERSION__=310",
         f"-I{stubs}", f"-I{runtime}", str(source)],
        check=True, capture_output=True, text=True,
    ).stdout


def literal(text):
    # Raw strings in pieces: compilers bound the length of one.
    pieces = [text[at : at + 8000] for at in range(0, len(text), 8000)] or [""]
    return "\n".join(f'R"SPLASH({piece})SPLASH"' for piece in pieces)


def program_text(runtime, stubs, source):
    text = preprocess(runtime, stubs, source)
    return without_tensor_ops(threadgroup_variables(function_constants(text)))


def main(runtime, output, sources):
    runtime = Path(runtime)
    shim = (runtime / "cuda" / "msl" / "metal_stdlib").read_text()
    out = [
        "// Generated by cuda/generate_kernels.py.",
        '#include "cuda/MetalKernels.hpp"',
        "",
        "namespace splash::cuda {",
        "extern const char *const kMetalShim;",
        f"const char *const kMetalShim =\n{literal(shim)};",
        "namespace {",
    ]
    table, names = [], set()
    with tempfile.TemporaryDirectory() as stubs:
        (Path(stubs) / "metal_stdlib").write_text("")
        (Path(stubs) / "MetalPerformancePrimitives").mkdir()
        (Path(stubs) / "MetalPerformancePrimitives" / "MetalPerformancePrimitives.h").write_text("")
        # The CUDA sources first: a Metal kernel of a name one of them has
        # taken is left out.
        written = lambda source: Path(source).suffix == ".cu"
        replaced = set()
        for number, source in enumerate(sorted(sources, key=lambda source: not written(source))):
            text = program_text(runtime, stubs, source)
            shared, definitions = apart(text)
            program = "#include <metal_stdlib>\n" + shared + "\n"
            out.append(f"const char kSource{number}[] =\n{literal(program)};")
            for index, (name, code, slots) in enumerate(kernels(text)):
                if not code or (name in replaced and not written(source)):
                    continue
                if written(source):
                    replaced.add(name)
                if name in names:
                    raise SystemExit(f"two kernels are named {name}")
                names.add(name)
                code = definitions.get(name, "") + code
                listed = ", ".join(f"{{{binding}, SlotKind::{kind}}}" for binding, kind in slots)
                out.append(f"constexpr MetalSlot kSlots{number}_{index}[] = {{{listed}}};")
                table.append(f'    {{"{name}", kSource{number}, R"SPLASH({code})SPLASH", kSlots{number}_{index}}},')
    out += [
        "const MetalKernelSource kKernels[] = {",
        *table,
        "};",
        "} // namespace",
        "",
        "std::span<const MetalKernelSource> metalKernelSources() noexcept { return kKernels; }",
        "",
        "} // namespace splash::cuda",
        "",
    ]
    Path(output).write_text("\n".join(out))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], sys.argv[3:])
