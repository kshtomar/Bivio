function [t,w] = backeuler(f, dfdy, a, b, alpha, N, maxiter, tol)
%BACKEULER Scalar backward Euler with Newton iteration at every step.
validateattributes(N, {'numeric'}, {'scalar','integer','positive','finite'});
validateattributes(maxiter, {'numeric'}, {'scalar','integer','positive','finite'});
validateattributes(tol, {'numeric'}, {'scalar','positive','finite'});
validateattributes(alpha, {'numeric'}, {'scalar','real','finite'});
validateattributes(a, {'numeric'}, {'scalar','real','finite'});
validateattributes(b, {'numeric'}, {'scalar','real','finite','>',a});
h = (b-a)/N;
t = linspace(a,b,N+1).';
w = zeros(N+1,1);
w(1) = alpha;
for i = 1:N
    z = w(i);                       % Initial guess: previous step value.
    converged = false;
    fprintf('\nTime step %d/%d: t = %.16g, initial guess = %.16g\n', ...
        i, N, t(i+1), z);
    fprintf(' iter             iterate                  update          |update|\n');
    for k = 1:maxiter
        residual = z-w(i)-h*f(t(i+1),z);
        derivative = 1-h*dfdy(t(i+1),z);
        if ~isfinite(residual) || ~isfinite(derivative) || derivative == 0
            error('backeuler:InvalidNewtonStep', ...
                'Invalid residual/derivative at time step %d, iteration %d.',i,k);
        end
        update = -residual/derivative;
        znew = z+update;
        if ~isfinite(znew)
            error('backeuler:NonfiniteIterate', ...
                'Nonfinite iterate at time step %d, iteration %d.',i,k);
        end
        change = abs(znew-z);
        fprintf('%5d  % .16e  % .16e  %.6e\n',k,znew,update,change);
        z = znew;
        if change < tol
            converged = true;
            break
        end
    end
    if ~converged
        error('backeuler:NoConvergence', ...
            'Newton failed at time step %d after %d iterations.',i,maxiter);
    end
    w(i+1) = z;
end
end
