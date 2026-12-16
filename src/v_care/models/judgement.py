from typing import Annotated, ClassVar, Literal

from pydantic import BaseModel, ConfigDict, Field, StringConstraints

from v_care.ai.models import ModelName

type Strategy = Literal[
    "config_change", "patch_update", "major_update", "disable", "uninstall"
]

type Reason = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1)]


class BaseJudgement(BaseModel):
    model_config: ClassVar[ConfigDict] = ConfigDict(extra="forbid")

    author: ModelName
    strategy: Strategy


class SuccessfulJudgement(BaseJudgement):
    fixes_vulnerability: Literal[True]


class FailedJudgement(BaseJudgement):
    fixes_vulnerability: Literal[False]
    reasons: Annotated[list[Reason], Field(min_length=1)]


type Judgement = Annotated[
    SuccessfulJudgement | FailedJudgement,
    Field(discriminator="fixes_vulnerability"),
]
