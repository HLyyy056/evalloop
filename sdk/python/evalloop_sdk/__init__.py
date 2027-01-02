"""EvalLoop v0.9.3 Python SDK — scientific anti-noise experiment governance & cross-machine provenance."""

from .client import (
    EvalLoopError,
    EvalLoopMcpClient,
    EvalLoopProtocolError,
    EvalLoopStateError,
    find_evalloop_binary,
)
from .loop import EvalLoop
from .provenance import (
    SessionProvenanceSpec,
    sha256_callable,
    sha256_file,
    sha256_tree,
    stat_signature_tree,
)
from .types import (
    AbaSamples,
    Candidate,
    Constraint,
    EvalObservation,
    EvalOutcome,
    Objective,
    PairedBinary,
    Scalar,
    compute_candidate_digest,
)

__version__ = "0.9.3"

__all__ = [
    "__version__",
    "AbaSamples",
    "Candidate",
    "Constraint",
    "EvalLoop",
    "EvalLoopError",
    "EvalLoopMcpClient",
    "EvalLoopProtocolError",
    "EvalLoopStateError",
    "EvalObservation",
    "EvalOutcome",
    "Objective",
    "PairedBinary",
    "Scalar",
    "SessionProvenanceSpec",
    "compute_candidate_digest",
    "find_evalloop_binary",
    "sha256_callable",
    "sha256_file",
    "sha256_tree",
    "stat_signature_tree",
]
