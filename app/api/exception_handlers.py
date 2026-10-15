from __future__ import annotations

from typing import Any

from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse


def _friendly_validation_message(field: str, error: dict[str, Any]) -> str:
    error_type = str(error.get("type") or "")

    if field == "email":
        if error_type == "missing":
            return "Email is required."
        return "Please enter a valid email address."

    if field == "password":
        if error_type == "missing":
            return "Password is required."
        return "Please enter a valid password."

    if field == "full_name":
        if error_type == "missing":
            return "Full name is required."
        return "Please enter a valid full name."

    if field == "otp":
        if error_type == "missing":
            return "OTP is required."
        return "Please enter a valid OTP."

    if error_type == "missing":
        return f"{field.replace('_', ' ').title()} is required."

    return "Invalid input."


def install_exception_handlers(app: FastAPI) -> None:
    @app.exception_handler(RequestValidationError)
    async def validation_exception_handler(
        request: Request,  # noqa: ARG001
        exc: RequestValidationError,
    ) -> JSONResponse:
        errors: list[dict[str, str]] = []
        for error in exc.errors():
            loc = error.get("loc") or ()
            field = str(loc[-1]) if loc else "body"
            errors.append(
                {
                    "field": field,
                    "message": _friendly_validation_message(field, error),
                }
            )

        if len(errors) == 1:
            detail = errors[0]["message"]
        else:
            detail = "Invalid input."

        return JSONResponse(
            status_code=422,
            content={
                "detail": detail,
                "errors": errors,
            },
        )
