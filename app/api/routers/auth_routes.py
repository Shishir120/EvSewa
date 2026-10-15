import random
from datetime import datetime, timedelta

from fastapi import APIRouter, Depends, HTTPException
from fastapi.security import OAuth2PasswordRequestForm
from sqlalchemy.orm import Session
from sqlalchemy.exc import IntegrityError

from app.services.auth import authenticate_user, get_current_user, get_user_by_email
from app.core.config import ACCESS_TOKEN_EXPIRE_MINUTES
from app.db.database import get_db
from app.services.email_service import send_otp_email, send_reset_email
from app.db.models import User
from app.db.schemas import (
    ForgotPasswordRequest,
    OTPVerify,
    RegisterRequest,
    ResetPasswordRequest,
    Token,
    UserOut,
)
from app.core.security import create_access_token, hash_password

router = APIRouter(prefix="/auth", tags=["auth"])


@router.post("/register")
def register(
    user: RegisterRequest,
    db: Session = Depends(get_db),
):
    existing_user = get_user_by_email(db, user.email)
    if existing_user:
        if existing_user.is_verified:
            raise HTTPException(status_code=409, detail="Email already registered")

        otp = str(random.randint(100000, 999999))
        expiry = datetime.utcnow() + timedelta(minutes=5)
        existing_user.otp = otp
        existing_user.otp_expiry = expiry

        try:
            db.flush()
            send_otp_email(existing_user.email, otp)
            db.commit()
        except HTTPException:
            db.rollback()
            raise
        except Exception as e:
            db.rollback()
            print("RESEND OTP ERROR:", e)
            raise HTTPException(status_code=500, detail="Registration failed")

        return {"message": "OTP resent to your email. Verify account."}

    if user.phone:
        phone_user = db.query(User).filter(User.phone == user.phone).first()
        if phone_user:
            raise HTTPException(status_code=409, detail="Phone already registered")

    otp = str(random.randint(100000, 999999))
    expiry = datetime.utcnow() + timedelta(minutes=5)
    hashed_password = hash_password(user.password)

    new_user = User(
        full_name=user.full_name,
        email=user.email,
        phone=user.phone,
        password=hashed_password,
        otp=otp,
        otp_expiry=expiry,
        is_verified=False,
    )

    try:
        db.add(new_user)
        db.flush()
        send_otp_email(user.email, otp)
        db.commit()
        db.refresh(new_user)
    except HTTPException:
        db.rollback()
        raise
    except IntegrityError as e:
        db.rollback()
        print("DB INTEGRITY ERROR:", e)
        raise HTTPException(status_code=409, detail="Email or phone already registered")
    except Exception as e:
        db.rollback()
        print("REGISTRATION ERROR:", e)
        raise HTTPException(status_code=500, detail="Registration failed")

    return {"message": "OTP sent to your email. Verify account."}


@router.post("/verify-otp")
def verify_otp(
    data: OTPVerify,
    db: Session = Depends(get_db),
):
    user = get_user_by_email(db, data.email)
    if not user:
        raise HTTPException(404, "User not found")
    if not user.otp:
        raise HTTPException(400, "No OTP pending")
    if datetime.utcnow() > user.otp_expiry:
        raise HTTPException(400, "OTP expired")
    if data.otp != user.otp:
        raise HTTPException(400, "Invalid OTP")

    user.is_verified = True
    user.otp = None
    user.otp_expiry = None

    try:
        db.commit()
    except Exception as e:
        db.rollback()
        print("VERIFY ERROR:", e)
        raise HTTPException(500, "Verification failed")

    return {"message": "Account verified successfully"}


@router.post("/login", response_model=Token)
def login(
    form: OAuth2PasswordRequestForm = Depends(),
    db: Session = Depends(get_db),
):
    user = authenticate_user(
        db,
        form.username,
        form.password,
    )

    token_exp = timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES)
    token = create_access_token({"sub": user.email}, token_exp)

    return {
        "access_token": token,
        "token_type": "bearer",
    }


@router.get("/me", response_model=UserOut)
def me(current: User = Depends(get_current_user)):
    return current


@router.get("/")
def root():
    return {"status": "EVSEWA Auth Running"}


@router.post("/forgot-password")
def forgot_password(
    payload: ForgotPasswordRequest,
    db: Session = Depends(get_db),
):
    user = get_user_by_email(db, payload.email)
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    code = str(random.randint(100000, 999999))
    expiry = datetime.utcnow() + timedelta(minutes=10)
    user.reset_code = code
    user.reset_expiry = expiry
    db.commit()

    send_reset_email(payload.email, code)
    return {"message": "Reset code sent to your email"}


@router.post("/reset-password")
def reset_password(
    payload: ResetPasswordRequest,
    db: Session = Depends(get_db),
):
    user = get_user_by_email(db, payload.email)
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    if not user.reset_code:
        raise HTTPException(status_code=400, detail="No reset code requested")
    if datetime.utcnow() > user.reset_expiry:
        raise HTTPException(status_code=400, detail="Reset code expired")
    if payload.code != user.reset_code:
        raise HTTPException(status_code=400, detail="Invalid reset code")

    user.password = hash_password(payload.new_password)
    user.reset_code = None
    user.reset_expiry = None
    db.commit()

    return {"message": "Password reset successful"}
