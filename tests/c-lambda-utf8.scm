;;; A malformed byte must not truncate the rest of a UTF-8 result.
(define sample
  (c-lambda (int) UTF-8-string
    #<<END-C
static char valid[] = "A\302\242\342\202\254\360\237\230\200B";
static char bad[] = "A\377B\302Z";
static char short_sequence[] = "A\342\202";
static char surrogate[] = "\355\240\200Z";
static char overlong[] = "A\340\200\200B";
static char too_large[] = "\364\220\200\200Z";
static char empty[] = "";
switch (___arg1) {
  case 0: ___result = valid; break;
  case 1: ___result = bad; break;
  case 2: ___result = short_sequence; break;
  case 3: ___result = surrogate; break;
  case 4: ___result = overlong; break;
  case 5: ___result = too_large; break;
  case 6: ___result = empty; break;
  default: ___result = 0;
}
END-C
))

(define (check i expected)
  (let ((actual (sample i)))
    (if (not (equal? actual expected))
        (error "UTF-8 conversion" i expected actual))))

(define max-char (c-lambda () int "___result = ___MAX_CHR;"))
(check 6 "")
(check 7 #f)
(if (>= (max-char) #x1f600)
    (check 0 "A\xa2;\x20ac;\x1f600;B"))
(if (>= (max-char) #xfffd)
    (begin
      (check 1 "A\xfffd;B\xfffd;Z")
      (check 2 "A\xfffd;\xfffd;")
      (check 3 "\xfffd;\xfffd;\xfffd;Z")
      (check 4 "A\xfffd;\xfffd;\xfffd;B")
      (check 5 "\xfffd;\xfffd;\xfffd;\xfffd;Z")))
