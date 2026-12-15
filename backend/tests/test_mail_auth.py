from app.mail_auth import authentication
from app.icloud.parse import body


def test_receiver_boundary():
    trace = ("Received", "from sender.test by mx.google.com with ESMTP; today")
    bad = ("Authentication-Results", "mx.google.com; spf=fail; dkim=fail; dmarc=fail")
    assert authentication("gmail", [bad]) is None
    assert authentication("gmail", [trace, ("From", "hi@example.test"), bad]) is None
    assert authentication("gmail", [trace, ("Received", "by other.test;"), bad]) is None
    assert authentication("gmail", [trace, ("ARC-Authentication-Results", bad[1])]) is None
    assert authentication("gmail", [trace, ("Authentication-Results", "mx.google.com.test; spf=fail"), bad]) is None
    assert authentication("gmail", [trace, ("Authentication-Results", "mx.google.com; spf=pass (x;dkim=fail)"),
                                    bad]) == {"spf": "pass"}


def test_exchange_composite():
    result = ("Authentication-Results", "spf=softfail smtp.mailfrom=example.test; dkim=fail; dmarc=fail; compauth=fail")
    assert authentication("outlook", [result, ("Received", "by mail.protection.outlook.com;")]) == {
        "spf": "softfail", "dkim": "fail", "dmarc": "fail"}
    assert authentication("outlook", [result, ("Received", "by other.test;")]) is None


def test_icloud_mime():
    parsed, _ = body(b"Received: from mail.test by mx01.mail.icloud.com;\r\n"
                     b"Authentication-Results: mx01.mail.icloud.com; dkim=fail;\r\n"
                     b" dkim=pass; spf=pass; dmarc=pass\r\nFrom: x@example.test\r\n\r\nhello")
    assert parsed.authentication == {"dkim": "pass", "spf": "pass", "dmarc": "pass"}
