import smtplib
from email.mime.multipart import MIMEMultipart
from email.mime.text import MIMEText

from fastapi import HTTPException

from app.core.config import EMAIL_ADDRESS, EMAIL_PASSWORD, SMTP_PORT, SMTP_SERVER


def send_otp_email(to_email: str, otp: str) -> None:
    msg = MIMEMultipart()
    msg["From"] = EMAIL_ADDRESS
    msg["To"] = to_email
    msg["Subject"] = "EVSEWA Verification Code"

    body = f"""
Your EVSEWA OTP is: {otp}

Valid for 5 minutes.
Do not share with anyone.
"""
    msg.attach(MIMEText(body, "plain"))

    try:
        server = smtplib.SMTP(SMTP_SERVER, SMTP_PORT)
        server.starttls()
        server.login(EMAIL_ADDRESS, EMAIL_PASSWORD)
        server.send_message(msg)
        server.quit()
    except Exception as e:
        print("EMAIL ERROR:", e)
        raise HTTPException(
            status_code=500,
            detail="OTP could not be sent",
        )


def send_reset_email(to_email: str, code: str) -> None:
    msg = MIMEMultipart()
    msg["From"] = EMAIL_ADDRESS
    msg["To"] = to_email
    msg["Subject"] = "EVSEWA Password Reset Code"

    body = f"""
Your EVSEWA password reset code is: {code}

Valid for 10 minutes.
Do not share with anyone.
"""
    msg.attach(MIMEText(body, "plain"))

    try:
        server = smtplib.SMTP(SMTP_SERVER, SMTP_PORT)
        server.starttls()
        server.login(EMAIL_ADDRESS, EMAIL_PASSWORD)
        server.send_message(msg)
        server.quit()
    except Exception as e:
        print("EMAIL ERROR:", e)
        raise HTTPException(
            status_code=500,
            detail="Reset code could not be sent",
        )


def send_delete_account_otp(to_email: str, otp: str) -> None:
    msg = MIMEMultipart()
    msg["From"] = EMAIL_ADDRESS
    msg["To"] = to_email
    msg["Subject"] = "EVSEWA Account Deletion OTP"

    body = f"""
Your EVSEWA account deletion OTP is: {otp}

Valid for 10 minutes.
If you did not request account deletion, ignore this email.
"""
    msg.attach(MIMEText(body, "plain"))

    try:
        server = smtplib.SMTP(SMTP_SERVER, SMTP_PORT)
        server.starttls()
        server.login(EMAIL_ADDRESS, EMAIL_PASSWORD)
        server.send_message(msg)
        server.quit()
    except Exception as e:
        print("EMAIL ERROR:", e)
        raise HTTPException(
            status_code=500,
            detail="Delete-account OTP could not be sent",
        )
