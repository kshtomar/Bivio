function I = trapezoid(f, a, b, n)
%TRAPEZOID Composite trapezoid rule for the integral of f over [a, b].
%   I = TRAPEZOID(f, a, b, n) uses n equal subintervals.
    if n < 1 || n ~= floor(n)
        error('trapezoid:n', 'n must be a positive integer');
    end
    x = linspace(a, b, n + 1);
    y = f(x);
    h = (b - a) / n;
    I = h * (sum(y) - (y(1) + y(end)) / 2);
end
