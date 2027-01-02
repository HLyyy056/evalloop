"""EvalLoop v0.8.1 Python SDK — scientific anti-noise experiment governance."""

from .client import (
    EvalLoopError,
    EvalLoopMcpClient,
    EvalLoopProtocolError,
    EvalLoopStateError,
    find_evalloop_binary,
)
from .loop import EvalLoop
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

__version__ = "0.8.1"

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
    "compute_candidate_digest",
    "find_evalloop_binary",
]
