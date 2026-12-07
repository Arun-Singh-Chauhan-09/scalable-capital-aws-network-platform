"""netcheck: validate the network design before Terraform touches AWS, and check AWS afterwards."""

from dataclasses import dataclass


@dataclass(frozen=True)
class Finding:
    level: str  # "error" or "warning"
    check: str
    message: str

    def __str__(self) -> str:
        return f"[{self.level.upper()}] {self.check}: {self.message}"


def error(check: str, message: str) -> Finding:
    return Finding("error", check, message)


def warning(check: str, message: str) -> Finding:
    return Finding("warning", check, message)
